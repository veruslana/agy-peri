import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

final class AgyWindowMonitor {
    private let remoteRx = try! NSRegularExpression(
        pattern: #"\((SSH|WSL|Remote|Container|Tunnel):\s*([^)]+)\)\s*$"#,
        options: [.caseInsensitive]
    )

    func runningAntigravityApps() -> [NSRunningApplication] {
        return NSWorkspace.shared.runningApplications.filter { app in
            if app.isTerminated { return false }
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            if bundle == PeriConstants.antigravityBundleId {
                return true
            }
            if bundle.contains("helper") || bundle.contains("renderer") || bundle.contains("gpu") {
                return false
            }
            let name = (app.localizedName ?? "").lowercased()
            return name == "antigravity" || name.hasPrefix("antigravity ")
        }
    }

    func detectAntigravityForeground() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        let bundle = (front.bundleIdentifier ?? "").lowercased()
        let name = (front.localizedName ?? "").lowercased()
        let isAgy = (bundle == PeriConstants.antigravityBundleId) ||
            (name == "antigravity" && !bundle.contains("helper"))
        if !isAgy || front.isHidden {
            return false
        }

        // On macOS, minimizing the last window keeps the app frontmost even though zero windows are on screen.
        // Surface Peri immediately when all Antigravity windows are minimized!
        return hasVisibleOnScreenWindow(pid: front.processIdentifier)
    }

    private func hasVisibleOnScreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for w in list {
            guard let ownerPid = w[kCGWindowOwnerPID as String] as? pid_t, ownerPid == pid else { continue }
            let layer = (w[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            if let boundsDict = w[kCGWindowBounds as String] as? [String: Any],
               let width = (boundsDict["Width"] as? NSNumber)?.doubleValue,
               let height = (boundsDict["Height"] as? NSNumber)?.doubleValue {
                if width >= 200 && height >= 150 {
                    return true
                }
            }
        }
        return false
    }

    func enumerateAgyWindows() -> [AgyWindowInfo] {
        let apps = runningAntigravityApps()
        guard !apps.isEmpty else { return [] }

        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1

        // Prefer Accessibility API when trusted (gives full window titles, minimized state & exact raise support)
        if AXIsProcessTrusted() {
            let axWindows = enumerateViaAccessibility(apps: apps, frontPid: frontPid)
            if !axWindows.isEmpty {
                return axWindows
            }
        }

        // Zero-permission fallback via CoreGraphics window list
        return enumerateViaCGWindowList(apps: apps, frontPid: frontPid)
    }

    private func enumerateViaAccessibility(apps: [NSRunningApplication], frontPid: pid_t) -> [AgyWindowInfo] {
        var result: [AgyWindowInfo] = []
        var syntheticIdBase: Int64 = 1

        for app in apps {
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
            guard err == .success, let axWinList = windowsRef as? [AXUIElement] else { continue }

            for (idx, axWin) in axWinList.enumerated() {
                // Skip non-standard tiny helper windows
                var subroleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(axWin, kAXSubroleAttribute as CFString, &subroleRef)
                if let subrole = subroleRef as? String,
                   subrole != (kAXStandardWindowSubrole as String) && subrole != (kAXDialogSubrole as String) {
                    continue
                }

                var titleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleRef)
                let rawTitle = ((titleRef as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveRaw = rawTitle.isEmpty ? "Antigravity" : rawTitle

                var minRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minRef)
                let isMinimized = ((minRef as? NSNumber)?.boolValue ?? false) || app.isHidden

                var mainRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(axWin, kAXMainAttribute as CFString, &mainRef)
                let isMain = (mainRef as? NSNumber)?.boolValue ?? (idx == 0)

                let isActive = (pid == frontPid) && !isMinimized && isMain
                let parsed = parseWindowTitle(effectiveRaw)

                // Encode pid in upper 32 bits and window index in lower 32 bits so focusAgy can find it reliably
                let winId = (Int64(pid) << 32) | Int64(idx + 1)
                syntheticIdBase += 1

                result.append(AgyWindowInfo(
                    windowId: winId,
                    pid: pid,
                    rawTitle: effectiveRaw,
                    title: parsed.displayTitle,
                    hostType: parsed.hostType,
                    hostName: parsed.hostName,
                    minimized: isMinimized,
                    active: isActive
                ))
            }
        }
        _ = syntheticIdBase
        return result
    }

    private func enumerateViaCGWindowList(apps: [NSRunningApplication], frontPid: pid_t) -> [AgyWindowInfo] {
        var pidToApp: [pid_t: NSRunningApplication] = [:]
        for a in apps { pidToApp[a.processIdentifier] = a }

        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var result: [AgyWindowInfo] = []
        var firstOnScreenSeenForPid = Set<pid_t>()

        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let app = pidToApp[pid] else { continue }
            let layer = (w[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }

            guard let boundsDict = w[kCGWindowBounds as String] as? [String: Any],
                  let width = (boundsDict["Width"] as? NSNumber)?.doubleValue,
                  let height = (boundsDict["Height"] as? NSNumber)?.doubleValue,
                  width >= 200 && height >= 150 else {
                continue
            }

            let winNum = (w[kCGWindowNumber as String] as? NSNumber)?.int64Value ?? 0
            let isOnScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
            let rawName = ((w[kCGWindowName as String] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isMinimized = !isOnScreen || app.isHidden

            let isFrontMostWindow = (pid == frontPid) && !isMinimized && !firstOnScreenSeenForPid.contains(pid)
            if isOnScreen {
                firstOnScreenSeenForPid.insert(pid)
            }

            let effectiveRaw = rawName.isEmpty
                ? (result.isEmpty ? "Antigravity" : "Antigravity #\(result.count + 1)")
                : rawName
            let parsed = parseWindowTitle(effectiveRaw)

            result.append(AgyWindowInfo(
                windowId: winNum,
                pid: pid,
                rawTitle: effectiveRaw,
                title: parsed.displayTitle,
                hostType: parsed.hostType,
                hostName: parsed.hostName,
                minimized: isMinimized,
                active: isFrontMostWindow
            ))
        }

        // If Antigravity is running (e.g. completely hidden with windows not returned by CG), keep app alive in list
        if result.isEmpty, let first = apps.first {
            result.append(AgyWindowInfo(
                windowId: Int64(first.processIdentifier),
                pid: first.processIdentifier,
                rawTitle: "Antigravity",
                title: "Antigravity",
                hostType: "local",
                hostName: "",
                minimized: true,
                active: false
            ))
        }

        return result
    }

    private func parseWindowTitle(_ rawTitle: String) -> (displayTitle: String, hostType: String, hostName: String) {
        let ns = rawTitle as NSString
        if let m = remoteRx.firstMatch(in: rawTitle, options: [], range: NSRange(location: 0, length: ns.length)),
           m.numberOfRanges >= 3 {
            let hostType = ns.substring(with: m.range(at: 1)).lowercased()
            let hostName = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            var display = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
            while display.hasSuffix("-") || display.hasSuffix(" ") {
                display.removeLast()
            }
            return (display.isEmpty ? rawTitle : display, hostType, hostName)
        }
        return (rawTitle, "local", "")
    }

    func focusAntigravityWindow(windowId: Int64) {
        let apps = runningAntigravityApps()
        guard !apps.isEmpty else { return }

        var targetApp = apps[0]
        var targetAxIndex: Int? = nil

        // Check if windowId was encoded as (pid << 32) | (idx + 1) by Accessibility enumeration
        if windowId > 0 {
            let encodedPid = pid_t(windowId >> 32)
            let encodedIdx = Int(windowId & 0xFFFF_FFFF)
            if encodedPid > 0, let matched = apps.first(where: { $0.processIdentifier == encodedPid }) {
                targetApp = matched
                if encodedIdx > 0 {
                    targetAxIndex = encodedIdx - 1
                }
            }
        }

        targetApp.unhide()

        // If Accessibility is trusted, un-minimize and raise the exact requested window
        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(targetApp.processIdentifier)
            var windowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let axWinList = windowsRef as? [AXUIElement], !axWinList.isEmpty {
                let standardWins = axWinList.filter { win in
                    var subroleRef: CFTypeRef?
                    _ = AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef)
                    if let subrole = subroleRef as? String {
                        return subrole == (kAXStandardWindowSubrole as String) || subrole == (kAXDialogSubrole as String)
                    }
                    return true
                }
                let pool = standardWins.isEmpty ? axWinList : standardWins
                let chosen: AXUIElement
                if let idx = targetAxIndex, idx >= 0, idx < pool.count {
                    chosen = pool[idx]
                } else {
                    chosen = pool[0]
                }
                AXUIElementSetAttributeValue(chosen, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(chosen, kAXRaiseAction as CFString)
            }
        }

        let hadVisibleWindow = hasVisibleOnScreenWindow(pid: targetApp.processIdentifier)
        if #available(macOS 14.0, *) {
            targetApp.activate()
        } else {
            targetApp.activate(options: [.activateIgnoringOtherApps])
        }

        // If all windows were minimized to Dock (and AX isn't granted), opening the bundle URL triggers macOS reopen & un-minimize!
        if !hadVisibleWindow, let bundleURL = targetApp.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg, completionHandler: nil)
        }
    }

    static func buildSignature(_ windows: [AgyWindowInfo]) -> String {
        return windows.map { w in
            "\(w.windowId)|\(w.rawTitle)|\(w.minimized)|\(w.active);"
        }.joined()
    }
}
