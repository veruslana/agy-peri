import AppKit
import Foundation
import WebKit

// MARK: - Non-Activating Transparent Floating Panel

final class PeriOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }
}

final class PeriWebView: WKWebView {
    var debugMode: Bool = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        if !debugMode {
            menu.items.removeAll()
        }
        super.willOpenMenu(menu, with: event)
    }
}

// MARK: - Main Overlay Controller

final class PeriOverlayController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let pluginRoot: String
    private let debugMode: Bool

    private let canvasW: CGFloat = 364
    private let canvasH: CGFloat = 490

    private var config: PeriConfig
    private var locales: [[String: Any]] = []
    private var skins: [[String: Any]] = []
    private var agyWindows: [AgyWindowInfo] = []
    private var lastWindowsSignature = ""

    private var panel: PeriOverlayPanel!
    private var webView: PeriWebView!
    private var schemeHandler: PeriSchemeHandler!
    private var webReady = false
    private var queuedEvents: [String] = []

    // Hit-test & hover state (DOM top-left coordinates within canvasW x canvasH)
    private var hitRect = CGRect(x: 364 - 20 - 226, y: 490 - 20 - 52, width: 226, height: 52)
    private var anchorRight = true
    private var anchorBottom = true
    private var isExpanded = false
    private var collapseRequested = false
    private var outsideTicks = 0

    // Visibility & lifecycle state
    private var forceHidden = false
    private var isOverlayShown = false
    private var hasActivity = false
    private var agyIsForeground = false
    private var previewForced = false
    private var hasSeenAgyWindow = false
    private var emptyAgyPollStreak = 0
    private var isShuttingDown = false
    private let agyExitGracePolls = 3

    // Drag state
    private var isDragging = false
    private var didMoveDuringDrag = false
    private var dragStartMouse = CGPoint.zero
    private var dragStartOrigin = CGPoint.zero
    private var dragTimer: Timer?

    // Timers & monitors
    private var focusPollTimer: Timer?
    private var pollTickCount = 0
    private var enumInFlight = false
    private var hoverGuardTimer: Timer?
    private var passthroughTimer: Timer?
    private var bgTreePollTimer: Timer?
    private var bgTreePollInFlight = false
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalDragMonitor: Any?
    private var localDragMonitor: Any?

    // Menu bar status item
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var toggleMenuItem: NSMenuItem!
    private var focusMenuItem: NSMenuItem!
    private var modeAutoMenuItem: NSMenuItem!
    private var modeAlwaysMenuItem: NSMenuItem!
    private var skinsMenuItem: NSMenuItem!
    private var openSkinsMenuItem: NSMenuItem!
    private var langMenuItem: NSMenuItem!
    private var demoMenuItem: NSMenuItem!
    private var demoWorkItem: NSMenuItem!
    private var demoDoneItem: NSMenuItem!
    private var demoWait5Item: NSMenuItem!
    private var demoErrItem: NSMenuItem!
    private var startupMenuItem: NSMenuItem!
    private var quitMenuItem: NSMenuItem!

    // Services
    private let windowMonitor = AgyWindowMonitor()
    private let lsClient = ConversationServiceClient()
    private var ipcServers: PeriIpcServers!

    init(pluginRoot: String, showImmediately: Bool, debugMode: Bool) {
        self.pluginRoot = pluginRoot
        self.debugMode = debugMode
        self.config = PeriConfig.load()
        super.init()

        self.locales = discoverLocales()
        ensureValidLanguage()
        self.agyIsForeground = windowMonitor.detectAntigravityForeground()
        if showImmediately {
            self.previewForced = true
        }

        setupPanelAndWebView()
        setupStatusBarMenu()
        setupMousePassthroughMonitors()
        startServices()
    }

    // MARK: - Panel & WKWebView Setup

    private func setupPanelAndWebView() {
        let initialOrigin = computeInitialWindowOrigin()
        let frame = NSRect(x: initialOrigin.x, y: initialOrigin.y, width: canvasW, height: canvasH)

        panel = PeriOverlayPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = PeriConstants.appName
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0.0
        panel.ignoresMouseEvents = true

        computeAnchorFlags()

        let webCfg = WKWebViewConfiguration()
        schemeHandler = PeriSchemeHandler(pluginRoot: pluginRoot)
        webCfg.setURLSchemeHandler(schemeHandler, forURLScheme: PeriConstants.customScheme)
        webCfg.mediaTypesRequiringUserActionForPlayback = []
        webCfg.preferences.setValue(debugMode, forKey: "developerExtrasEnabled")

        let contentController = WKUserContentController()
        contentController.add(self, name: "periHost")

        // Compatibility shim so ui/app.js works identically on Windows WebView2 and macOS WKWebView
        let bridgeScript = """
        (function() {
          var listeners = [];
          window.__periReceive = function(msg) {
            var ev = { data: msg };
            for (var i = 0; i < listeners.length; i++) {
              try { listeners[i](ev); } catch (e) {}
            }
          };
          window.chrome = window.chrome || {};
          window.chrome.webview = {
            postMessage: function(payload) {
              try {
                window.webkit.messageHandlers.periHost.postMessage(payload);
              } catch (e) {}
            },
            addEventListener: function(type, fn) {
              if (type === "message" && typeof fn === "function") {
                listeners.push(fn);
              }
            },
            removeEventListener: function(type, fn) {
              if (type === "message") {
                var idx = listeners.indexOf(fn);
                if (idx >= 0) listeners.splice(idx, 1);
              }
            }
          };
        })();
        """
        let userScript = WKUserScript(source: bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        contentController.addUserScript(userScript)
        webCfg.userContentController = contentController

        webView = PeriWebView(frame: NSRect(x: 0, y: 0, width: canvasW, height: canvasH), configuration: webCfg)
        webView.debugMode = debugMode
        webView.navigationDelegate = self
        webView.autoresizingMask = [.width, .height]
        webView.setValue(false, forKey: "drawsBackground")
        if #available(macOS 12.0, *) {
            webView.underPageBackgroundColor = .clear
        }

        panel.contentView = webView

        if let url = URL(string: PeriConstants.uiEntryUrl) {
            webView.load(URLRequest(url: url))
        }
    }

    private func computeInitialWindowOrigin() -> CGPoint {
        if config.HasPosition && isSavedPositionOnAnyScreen(left: config.Left, top: config.Top) {
            return CGPoint(x: config.Left, y: config.Top)
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let wa = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Bottom-right corner of visible work area (AppKit origin is bottom-left)
        return CGPoint(x: wa.maxX - canvasW - 4, y: wa.minY + 4)
    }

    private func isSavedPositionOnAnyScreen(left: Double, top: Double) -> Bool {
        let cx = CGFloat(left) + hitRect.midX
        let cy = CGFloat(top) + (canvasH - hitRect.midY)
        let center = CGPoint(x: cx, y: cy)
        for screen in NSScreen.screens {
            if screen.visibleFrame.contains(center) {
                return true
            }
        }
        return false
    }

    private func computeAnchorFlags() {
        let f = panel.frame
        let cx = f.minX + hitRect.midX
        let cy = f.minY + (canvasH - hitRect.midY)
        let center = CGPoint(x: cx, y: cy)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let wa = screen?.visibleFrame else {
            anchorRight = true
            anchorBottom = true
            return
        }
        anchorRight = cx > wa.midX
        // In AppKit y grows upward: bottom half means cy < wa.midY
        anchorBottom = cy < wa.midY
    }

    private func hitRectInScreenCoords(grace: CGFloat) -> NSRect {
        let f = panel.frame
        let x = f.minX + hitRect.minX - grace
        let y = f.minY + (canvasH - hitRect.maxY) - grace
        return NSRect(x: x, y: y, width: hitRect.width + grace * 2, height: hitRect.height + grace * 2)
    }

    // MARK: - Services Startup

    private func startServices() {
        ipcServers = PeriIpcServers(httpPort: config.HttpPort) { [weak self] rawJson, allowControl in
            self?.handleIncomingHookJson(rawJson, allowControlCommands: allowControl)
        }
        ipcServers.start()
        startFocusMonitor()
        startHoverGuardTimer()
        initBgTreePollTimer()
    }

    // MARK: - WKNavigationDelegate & WKScriptMessageHandler

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webReady = true
        pushInitPayload()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            PeriIpcServers.drainPendingEvents { rawJson, allowControl in
                self?.handleIncomingHookJson(rawJson, allowControlCommands: allowControl)
            }
        }

        while !queuedEvents.isEmpty {
            let ev = queuedEvents.removeFirst()
            postToJs(ev)
        }

        updateOverlayVisibility(instant: true)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "periHost", let msg = message.body as? [String: Any],
              let type = msg["type"] as? String else {
            return
        }

        switch type {
        case "focusAgy":
            var reqHwnd: Int64 = 0
            if let num = msg["hwnd"] as? NSNumber {
                reqHwnd = num.int64Value
            } else if let str = msg["hwnd"] as? String, let parsed = Int64(str) {
                reqHwnd = parsed
            }
            windowMonitor.focusAntigravityWindow(windowId: reqHwnd)

        case "dragStart":
            beginManualDrag()

        case "dragEnd":
            endManualDrag()

        case "hitRect":
            let x = (msg["x"] as? NSNumber)?.doubleValue ?? 0
            let y = (msg["y"] as? NSNumber)?.doubleValue ?? 0
            let w = max(40.0, (msg["w"] as? NSNumber)?.doubleValue ?? 226)
            let h = max(30.0, (msg["h"] as? NSNumber)?.doubleValue ?? 52)
            hitRect = CGRect(x: x, y: y, width: w, height: h)
            if let exp = (msg["expanded"] as? NSNumber)?.boolValue {
                setExpandedState(exp)
            }
            updateMousePassthrough()

        case "prepareExpand", "commitCollapse", "setExpanded", "setSize":
            break

        case "updateConfig":
            if let vis = msg["visibilityMode"] as? String {
                config.VisibilityMode = vis
                syncTrayModeChecks()
            }
            if let skinId = msg["skinId"] as? String {
                config.SkinId = skinId
            }
            if let lang = msg["language"] as? String {
                config.Language = lang
                ensureValidLanguage()
                applyTrayLocale()
            }
            if let muted = (msg["muted"] as? NSNumber)?.boolValue {
                config.Muted = muted
            }
            if let arr = msg["milestones"] as? [Any] {
                let parsed = arr.compactMap { ($0 as? NSNumber)?.intValue ?? Int("\($0)") }
                    .filter { $0 > 0 && $0 <= 240 }
                    .sorted()
                config.Milestones = parsed
            }
            config.save()
            skins = discoverSkins()
            rebuildSkinsTrayMenu()
            updateOverlayVisibility(instant: false)

        case "reloadAssets":
            pushInitPayload()

        case "openSkinsFolder":
            openSkinsFolder()

        case "activityState":
            hasActivity = (msg["active"] as? NSNumber)?.boolValue ?? false
            updateOverlayVisibility(instant: false)

        case "hideNow":
            forceHidden = true
            previewForced = false
            updateOverlayVisibility(instant: false)

        case "verifyIdle":
            let rootId = (msg["rootId"] as? String) ?? ""
            let verifySeq = (msg["verifySeq"] as? NSNumber)?.int64Value ?? 0
            handleVerifyIdleRequest(rootId: rootId, verifySeq: verifySeq)

        case "watchRoots":
            var roots: [String] = []
            if let arr = msg["rootIds"] as? [Any] {
                roots = arr.compactMap { $0 as? String }
            }
            updateWatchedRoots(roots)

        default:
            break
        }
    }

    private func postToJs(_ json: String) {
        let sendBlock = { [weak self] in
            guard let self = self, self.webReady else { return }
            let safe = json
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            self.webView.evaluateJavaScript("window.__periReceive(\(safe));", completionHandler: nil)
        }
        if Thread.isMainThread {
            sendBlock()
        } else {
            DispatchQueue.main.async(execute: sendBlock)
        }
    }

    private func pushInitPayload() {
        locales = discoverLocales()
        ensureValidLanguage()
        skins = discoverSkins()
        rebuildSkinsTrayMenu()

        agyWindows = windowMonitor.enumerateAgyWindows()
        lastWindowsSignature = AgyWindowMonitor.buildSignature(agyWindows)
        if !agyWindows.isEmpty {
            hasSeenAgyWindow = true
            emptyAgyPollStreak = 0
        }
        rebuildWindowsTraySubmenu()
        applyTrayLocale()

        let msg: [String: Any] = [
            "type": "init",
            "config": config.toDictionary(),
            "skins": skins,
            "locales": locales,
            "agyWindows": agyWindows.map { $0.toDictionary() },
            "agyForeground": agyIsForeground,
            "anchorRight": anchorRight,
            "anchorBottom": anchorBottom
        ]
        if let json = PeriConstants.serializeJSON(msg) {
            postToJs(json)
        }
    }

    // MARK: - Locales & Skins Discovery

    private func discoverLocales() -> [[String: Any]] {
        var list: [[String: Any]] = []
        let dir = (pluginRoot as NSString).appendingPathComponent("locales")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return list }

        for file in files.filter({ $0.lowercased().hasSuffix(".json") }).sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let full = (dir as NSString).appendingPathComponent(file)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: full)),
                  var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            if obj["id"] == nil {
                obj["id"] = (file as NSString).deletingPathExtension
            }
            list.append(obj)
        }
        return list
    }

    private func ensureValidLanguage() {
        if config.Language.isEmpty {
            let preferred = Locale.preferredLanguages.first ?? "en"
            config.Language = preferred.lowercased().hasPrefix("zh") ? "zh-CN" : "en"
        }

        if let match = locales.first(where: { (($0["id"] as? String) ?? "").caseInsensitiveCompare(config.Language) == .orderedSame }),
           let matchedId = match["id"] as? String {
            config.Language = matchedId
            return
        }
        if let firstId = locales.first?["id"] as? String {
            config.Language = firstId
        }
    }

    private func t(_ key: String, _ fallback: String) -> String {
        let active = locales.first(where: { (($0["id"] as? String) ?? "").caseInsensitiveCompare(config.Language) == .orderedSame })
        let en = locales.first(where: { (($0["id"] as? String) ?? "").caseInsensitiveCompare("en") == .orderedSame })
        if let v = lookupString(active, key) { return v }
        if let v = lookupString(en, key) { return v }
        return fallback
    }

    private func lookupString(_ loc: [String: Any]?, _ key: String) -> String? {
        guard let strings = loc?["strings"] as? [String: Any],
              let val = strings[key] as? String else {
            return nil
        }
        return val
    }

    private func getSkinLocalizedName(_ skin: [String: Any]) -> String {
        if let names = skin["names"] as? [String: Any] {
            if let v = names[config.Language] as? String, !v.isEmpty { return v }
            if let v = names["en"] as? String, !v.isEmpty { return v }
        }
        if let name = skin["name"] as? String, !name.isEmpty { return name }
        if let id = skin["id"] as? String, !id.isEmpty { return id }
        return "Skin"
    }

    private func discoverSkins() -> [[String: Any]] {
        var list: [[String: Any]] = []
        let skinsDir = (pluginRoot as NSString).appendingPathComponent("skins")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: skinsDir) else { return list }

        for folder in entries.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let dirPath = (skinsDir as NSString).appendingPathComponent(folder)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue else { continue }
            let manifestPath = (dirPath as NSString).appendingPathComponent("skin.json")
            guard fm.fileExists(atPath: manifestPath),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
                  var skin = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            skin["folder"] = folder
            if skin["id"] == nil { skin["id"] = folder }
            skin["baseUrl"] = PeriConstants.skinsBaseUrlPrefix + folder + "/"
            list.append(skin)
        }
        return list
    }

    // MARK: - Click-Through & Hover Guard

    private func setupMousePassthroughMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            self?.updateMousePassthrough()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.updateMousePassthrough()
            return event
        }
        // Lightweight fallback poll when visible so mouse entry works even over secure-input apps
        passthroughTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            self?.updateMousePassthrough()
        }
    }

    private func updateMousePassthrough() {
        guard isOverlayShown else {
            if !panel.ignoresMouseEvents {
                panel.ignoresMouseEvents = true
            }
            return
        }
        if isDragging {
            if panel.ignoresMouseEvents {
                panel.ignoresMouseEvents = false
            }
            return
        }
        let mouse = NSEvent.mouseLocation
        let grace: CGFloat = isExpanded ? 8.0 : 4.0
        let inside = hitRectInScreenCoords(grace: grace).contains(mouse)
        let shouldIgnore = !inside
        if panel.ignoresMouseEvents != shouldIgnore {
            panel.ignoresMouseEvents = shouldIgnore
        }
    }

    private func setExpandedState(_ expanded: Bool) {
        if isExpanded == expanded {
            if expanded { collapseRequested = false }
            return
        }
        isExpanded = expanded
        outsideTicks = 0
        collapseRequested = false
        if expanded {
            startHoverGuardTimerIfNeeded()
        } else {
            hoverGuardTimer?.invalidate()
            hoverGuardTimer = nil
        }
    }

    private func startHoverGuardTimer() {
        // Started on demand when expanded
    }

    private func startHoverGuardTimerIfNeeded() {
        hoverGuardTimer?.invalidate()
        hoverGuardTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
            guard let self = self, self.isExpanded, !self.isDragging else {
                self?.outsideTicks = 0
                return
            }
            let mouse = NSEvent.mouseLocation
            let inside = self.hitRectInScreenCoords(grace: 10.0).contains(mouse)
            if inside {
                self.outsideTicks = 0
                if self.collapseRequested {
                    self.collapseRequested = false
                    self.postToJs("{\"type\":\"cancelCollapse\"}")
                }
            } else {
                self.outsideTicks += 1
                if self.outsideTicks >= 2 && !self.collapseRequested {
                    self.collapseRequested = true
                    self.postToJs("{\"type\":\"beginCollapse\"}")
                }
            }
        }
    }

    // MARK: - Smooth Multi-Display Dragging

    private func beginManualDrag() {
        guard !isDragging else { return }
        isDragging = true
        didMoveDuringDrag = false
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = panel.frame.origin
        panel.ignoresMouseEvents = false

        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] ev in
            if ev.type == .leftMouseUp {
                self?.endManualDrag()
            } else {
                self?.updateDragPosition()
            }
        }
        localDragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] ev in
            if ev.type == .leftMouseUp {
                self?.endManualDrag()
            } else {
                self?.updateDragPosition()
            }
            return ev
        }
        dragTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isDragging else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                self.endManualDrag()
                return
            }
            self.updateDragPosition()
        }
    }

    private func updateDragPosition() {
        guard isDragging else { return }
        let cur = NSEvent.mouseLocation
        let dx = cur.x - dragStartMouse.x
        let dy = cur.y - dragStartMouse.y
        if abs(dx) > 2 || abs(dy) > 2 {
            didMoveDuringDrag = true
        }

        let unionRect = NSScreen.screens.reduce(NSRect.null) { acc, s in
            acc.isNull ? s.visibleFrame : acc.union(s.visibleFrame)
        }
        let bounds = unionRect.isNull ? NSRect(x: 0, y: 0, width: 1920, height: 1080) : unionRect

        // Clamp so the visible hitRect stays comfortably inside the combined virtual display area
        let minX = bounds.minX - hitRect.minX + 4
        let maxX = bounds.maxX - hitRect.maxX - 4
        let minY = bounds.minY - (canvasH - hitRect.maxY) + 4
        let maxY = bounds.maxY - (canvasH - hitRect.minY) - 4

        let nx = min(max(dragStartOrigin.x + dx, minX), maxX)
        let ny = min(max(dragStartOrigin.y + dy, minY), maxY)
        panel.setFrameOrigin(CGPoint(x: nx, y: ny))
    }

    private func endManualDrag() {
        guard isDragging else { return }
        isDragging = false
        dragTimer?.invalidate()
        dragTimer = nil
        if let m = globalDragMonitor { NSEvent.removeMonitor(m); globalDragMonitor = nil }
        if let m = localDragMonitor { NSEvent.removeMonitor(m); localDragMonitor = nil }

        if didMoveDuringDrag {
            // Keep visible element anchored at exact drop screen position while flipping canvas quadrant cleanly
            let visScreenLeft = panel.frame.minX + hitRect.minX
            let visScreenBottom = panel.frame.minY + (canvasH - hitRect.maxY)
            let visW = hitRect.width
            let visH = hitRect.height

            computeAnchorFlags()
            let desiredLocalX: CGFloat = anchorRight ? (canvasW - 20.0 - visW) : 20.0
            let desiredLocalY: CGFloat = anchorBottom ? (canvasH - 20.0 - visH) : 20.0
            let desiredAppKitLocalBottom = canvasH - (desiredLocalY + visH)

            let newOriginX = visScreenLeft - desiredLocalX
            let newOriginY = visScreenBottom - desiredAppKitLocalBottom
            panel.setFrameOrigin(CGPoint(x: newOriginX, y: newOriginY))
            hitRect = CGRect(x: desiredLocalX, y: desiredLocalY, width: visW, height: visH)

            config.Left = Double(newOriginX)
            config.Top = Double(newOriginY)
            config.HasPosition = true
            config.save()

            let anchorMsg: [String: Any] = [
                "type": "anchor",
                "anchorRight": anchorRight,
                "anchorBottom": anchorBottom
            ]
            if let json = PeriConstants.serializeJSON(anchorMsg) {
                postToJs(json)
            }
        }

        postToJs("{\"type\":\"dragEnded\"}")
        updateMousePassthrough()
    }

    // MARK: - Focus Monitor & Auto-Visibility

    private func startFocusMonitor() {
        focusPollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self = self, !self.isShuttingDown else { return }

            let prevFg = self.agyIsForeground
            self.agyIsForeground = self.windowMonitor.detectAntigravityForeground()
            self.pollTickCount += 1

            if (self.pollTickCount % 4 == 0 || self.agyIsForeground != prevFg) && !self.enumInFlight {
                self.enumInFlight = true
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let self = self else { return }
                    let wins = self.windowMonitor.enumerateAgyWindows()
                    let sig = AgyWindowMonitor.buildSignature(wins)
                    DispatchQueue.main.async {
                        self.enumInFlight = false
                        if self.isShuttingDown { return }

                        if !wins.isEmpty {
                            self.hasSeenAgyWindow = true
                            self.emptyAgyPollStreak = 0
                        } else if self.hasSeenAgyWindow {
                            self.emptyAgyPollStreak += 1
                        }

                        if sig != self.lastWindowsSignature {
                            self.lastWindowsSignature = sig
                            self.agyWindows = wins
                            self.rebuildWindowsTraySubmenu()
                            let wMsg: [String: Any] = [
                                "type": "agyWindows",
                                "windows": wins.map { $0.toDictionary() }
                            ]
                            if let json = PeriConstants.serializeJSON(wMsg) {
                                self.postToJs(json)
                            }
                            self.updateOverlayVisibility(instant: false)
                        }

                        if self.hasSeenAgyWindow && self.emptyAgyPollStreak >= self.agyExitGracePolls && !self.isDragging {
                            self.shutdownPeri()
                        }
                    }
                }
            }

            if self.agyIsForeground != prevFg {
                let fgMsg: [String: Any] = [
                    "type": "agyFocus",
                    "foreground": self.agyIsForeground
                ]
                if let json = PeriConstants.serializeJSON(fgMsg) {
                    self.postToJs(json)
                }

                if self.agyIsForeground {
                    self.forceHidden = false
                    if self.config.VisibilityMode == "auto" {
                        self.previewForced = false
                    }
                }
                self.updateOverlayVisibility(instant: false)
            }
        }
    }

    private func updateOverlayVisibility(instant: Bool) {
        let shouldShow: Bool
        if forceHidden {
            shouldShow = false
        } else if hasSeenAgyWindow && agyWindows.isEmpty {
            shouldShow = false
        } else if config.VisibilityMode == "always" || previewForced {
            shouldShow = true
        } else {
            let agyOpen = !agyWindows.isEmpty || hasActivity
            shouldShow = !agyIsForeground && agyOpen
        }

        if shouldShow == isOverlayShown && !instant {
            return
        }

        isOverlayShown = shouldShow
        postToJs(shouldShow ? "{\"type\":\"visibility\",\"visible\":true}" : "{\"type\":\"visibility\",\"visible\":false}")

        if shouldShow {
            panel.orderFrontRegardless()
            if instant {
                panel.alphaValue = 1.0
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1.0
                }
            }
            updateMousePassthrough()
        } else {
            if isExpanded {
                setExpandedState(false)
            }
            panel.ignoresMouseEvents = true
            if instant {
                panel.alphaValue = 0.0
                panel.orderOut(nil)
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    panel.animator().alphaValue = 0.0
                }, completionHandler: { [weak self] in
                    guard let self = self, !self.isOverlayShown else { return }
                    self.panel.orderOut(nil)
                })
            }
        }
    }

    // MARK: - Incoming Hook & LS Enrichment

    private func handleIncomingHookJson(_ rawJson: String, allowControlCommands: Bool) {
        guard let data = rawJson.data(using: .utf8),
              var parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            PeriConstants.appendLog(source: "host", message: "Malformed incoming hook JSON")
            return
        }

        var lsAddr: String? = nil
        var lsToken: String? = nil
        if let addrVal = parsed.removeValue(forKey: "_lsAddr") as? String, allowControlCommands {
            lsAddr = addrVal
        }
        if let tokVal = parsed.removeValue(forKey: "_lsToken") as? String, allowControlCommands {
            lsToken = tokVal
        }
        if allowControlCommands, let addr = lsAddr, let tok = lsToken, !addr.isEmpty, !tok.isEmpty {
            let cid = (parsed["conversationId"] as? String) ?? ""
            lsClient.registerEndpoint(conversationId: cid, address: addr, token: tok)
        }

        if let cmd = parsed["_cmd"] as? String {
            guard allowControlCommands else { return }
            let phase = (parsed["phase"] as? String) ?? "working"
            let value = parsed["value"] as? String
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if cmd == "show" {
                    self.forceHidden = false
                    self.previewForced = true
                    self.updateOverlayVisibility(instant: false)
                } else if cmd == "demo" {
                    self.sendDemoEvent(phase)
                } else if cmd == "mode", let val = value {
                    self.config.VisibilityMode = val
                    self.config.save()
                    self.syncTrayModeChecks()
                    self.pushInitPayload()
                    self.updateOverlayVisibility(instant: false)
                }
            }
            return
        }

        // Enrich local hook events off the main thread
        if allowControlCommands && !Thread.isMainThread {
            lsClient.enrichEvent(&parsed)
        }

        guard let sanitizedJson = PeriConstants.serializeJSON(parsed) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.hasActivity = true
            self.forceHidden = false

            let envelope = "{\"type\":\"hookEvent\",\"event\":\(sanitizedJson)}"
            if self.webReady {
                self.postToJs(envelope)
            } else {
                self.queuedEvents.append(envelope)
            }
            self.updateOverlayVisibility(instant: false)
        }
    }

    private func handleVerifyIdleRequest(rootId: String, verifySeq: Int64) {
        guard !rootId.isEmpty else { return }
        lsClient.verifyIdleAsync(rootId: rootId, verifySeq: verifySeq) { [weak self] reply in
            if let json = PeriConstants.serializeJSON(reply) {
                self?.postToJs(json)
            }
        }
    }

    private func updateWatchedRoots(_ roots: [String]) {
        let hasAny = lsClient.updateWatchedRoots(roots)
        if hasAny {
            if bgTreePollTimer == nil {
                initBgTreePollTimer()
            }
        } else {
            bgTreePollTimer?.invalidate()
            bgTreePollTimer = nil
        }
    }

    private func initBgTreePollTimer() {
        bgTreePollTimer?.invalidate()
        guard !lsClient.snapshotWatchedRoots().isEmpty else { return }
        bgTreePollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self, !self.isShuttingDown, !self.bgTreePollInFlight else { return }
            if self.lsClient.snapshotWatchedRoots().isEmpty {
                self.bgTreePollTimer?.invalidate()
                self.bgTreePollTimer = nil
                return
            }
            self.bgTreePollInFlight = true
            self.lsClient.pollWatchedRootsAsync(
                onResult: { [weak self] msg in
                    if let json = PeriConstants.serializeJSON(msg) {
                        self?.postToJs(json)
                    }
                },
                onDone: { [weak self] in
                    DispatchQueue.main.async {
                        self?.bgTreePollInFlight = false
                    }
                }
            )
        }
    }

    private func sendDemoEvent(_ phase: String) {
        hasActivity = true
        forceHidden = false
        previewForced = true
        let msg: [String: Any] = ["type": "demo", "phase": phase]
        if let json = PeriConstants.serializeJSON(msg) {
            postToJs(json)
        }
        updateOverlayVisibility(instant: false)
    }

    // MARK: - macOS Menu Bar Status Item

    private func setupStatusBarMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = createPeriMenuBarIcon()
            button.toolTip = "Peri — Antigravity Floating Companion"
        }

        statusMenu = NSMenu()

        toggleMenuItem = NSMenuItem(title: "", action: #selector(onToggleOverlay), keyEquivalent: "")
        toggleMenuItem.target = self
        statusMenu.addItem(toggleMenuItem)

        focusMenuItem = NSMenuItem(title: "", action: #selector(onFocusAgyDefault), keyEquivalent: "")
        focusMenuItem.target = self
        statusMenu.addItem(focusMenuItem)

        statusMenu.addItem(NSMenuItem.separator())

        modeAutoMenuItem = NSMenuItem(title: "", action: #selector(onModeAuto), keyEquivalent: "")
        modeAutoMenuItem.target = self
        statusMenu.addItem(modeAutoMenuItem)

        modeAlwaysMenuItem = NSMenuItem(title: "", action: #selector(onModeAlways), keyEquivalent: "")
        modeAlwaysMenuItem.target = self
        statusMenu.addItem(modeAlwaysMenuItem)

        statusMenu.addItem(NSMenuItem.separator())

        skinsMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        skinsMenuItem.submenu = NSMenu()
        statusMenu.addItem(skinsMenuItem)

        openSkinsMenuItem = NSMenuItem(title: "", action: #selector(onOpenSkinsFolder), keyEquivalent: "")
        openSkinsMenuItem.target = self
        statusMenu.addItem(openSkinsMenuItem)

        langMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        langMenuItem.submenu = NSMenu()
        statusMenu.addItem(langMenuItem)

        demoMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let demoSub = NSMenu()
        demoWorkItem = NSMenuItem(title: "", action: #selector(onDemoWorking), keyEquivalent: "")
        demoWorkItem.target = self
        demoDoneItem = NSMenuItem(title: "", action: #selector(onDemoDone), keyEquivalent: "")
        demoDoneItem.target = self
        demoWait5Item = NSMenuItem(title: "", action: #selector(onDemoWait5), keyEquivalent: "")
        demoWait5Item.target = self
        demoErrItem = NSMenuItem(title: "", action: #selector(onDemoError), keyEquivalent: "")
        demoErrItem.target = self
        demoSub.addItem(demoWorkItem)
        demoSub.addItem(demoDoneItem)
        demoSub.addItem(demoWait5Item)
        demoSub.addItem(demoErrItem)
        demoMenuItem.submenu = demoSub
        statusMenu.addItem(demoMenuItem)

        statusMenu.addItem(NSMenuItem.separator())

        startupMenuItem = NSMenuItem(title: "", action: #selector(onToggleLaunchAtLogin), keyEquivalent: "")
        startupMenuItem.target = self
        statusMenu.addItem(startupMenuItem)

        quitMenuItem = NSMenuItem(title: "", action: #selector(onQuit), keyEquivalent: "q")
        quitMenuItem.target = self
        statusMenu.addItem(quitMenuItem)

        statusItem.menu = statusMenu
        syncTrayModeChecks()
        applyTrayLocale()
    }

    private func applyTrayLocale() {
        toggleMenuItem.title = t("trayToggle", "Show / Hide Peri")
        focusMenuItem.title = t("trayFocusAgy", "Focus Antigravity Window")
        modeAutoMenuItem.title = t("trayModeAuto", "Auto Mode")
        modeAlwaysMenuItem.title = t("trayModeAlways", "Always On Top")
        skinsMenuItem.title = t("traySkins", "Switch Skin")
        openSkinsMenuItem.title = t("trayOpenSkins", "Open Skins Folder")
        langMenuItem.title = t("trayLanguage", "Language")
        demoMenuItem.title = t("trayDemo", "Preview States")
        demoWorkItem.title = t("trayDemoWorking", "Working")
        demoDoneItem.title = t("trayDemoDone", "Just Finished")
        demoWait5Item.title = t("trayDemoWait5", "Waiting 5m")
        demoErrItem.title = t("trayDemoError", "Tool Error")
        startupMenuItem.title = t("trayStartupMac", t("trayStartup", "Launch at Login"))
        startupMenuItem.state = isLaunchAtLoginEnabled() ? .on : .off
        quitMenuItem.title = t("trayQuit", "Quit Peri")

        if let langSub = langMenuItem.submenu {
            langSub.removeAllItems()
            for loc in locales {
                let id = (loc["id"] as? String) ?? ""
                let name = (loc["name"] as? String) ?? id
                let item = NSMenuItem(title: name, action: #selector(onSelectLanguage(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                item.state = (id.caseInsensitiveCompare(config.Language) == .orderedSame) ? .on : .off
                langSub.addItem(item)
            }
        }
    }

    private func rebuildSkinsTrayMenu() {
        guard let sub = skinsMenuItem?.submenu else { return }
        sub.removeAllItems()
        for skin in skins {
            let id = (skin["id"] as? String) ?? ""
            let name = getSkinLocalizedName(skin)
            let item = NSMenuItem(title: name, action: #selector(onSelectSkin(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = (id.caseInsensitiveCompare(config.SkinId) == .orderedSame) ? .on : .off
            sub.addItem(item)
        }
    }

    private func rebuildWindowsTraySubmenu() {
        guard focusMenuItem != nil else { return }
        if agyWindows.count <= 1 {
            focusMenuItem.submenu = nil
            return
        }
        let sub = NSMenu()
        for w in agyWindows {
            var title = w.title
            if title.count > 34 {
                title = String(title.prefix(31)) + "..."
            }
            let tag = w.hostType == "local"
                ? t("winLocal", "LOCAL")
                : "\(w.hostType.uppercased()): \(w.hostName)"
            let stateTxt = w.active
                ? t("winActive", "Active")
                : (w.minimized ? t("winMinimized", "Minimized") : t("winBg", "Background"))
            let item = NSMenuItem(
                title: "[\(tag)] \(title) (\(stateTxt))",
                action: #selector(onFocusSpecificWindow(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSNumber(value: w.windowId)
            item.state = w.active ? .on : .off
            sub.addItem(item)
        }
        focusMenuItem.submenu = sub
    }

    private func syncTrayModeChecks() {
        modeAutoMenuItem?.state = (config.VisibilityMode == "auto") ? .on : .off
        modeAlwaysMenuItem?.state = (config.VisibilityMode == "always") ? .on : .off
    }

    private func createPeriMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high

            // Dark orbital disc
            NSColor(calibratedRed: 12.0 / 255.0, green: 18.0 / 255.0, blue: 34.0 / 255.0, alpha: 0.94).setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 16, height: 16)).fill()

            // Tilted cyan orbital ring
            NSGraphicsContext.saveGraphicsState()
            let transform = AffineTransform(translationByX: 9, byY: 9)
            (transform as NSAffineTransform).concat()
            let rot = AffineTransform(rotationByDegrees: 26)
            (rot as NSAffineTransform).concat()
            NSColor(calibratedRed: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0, alpha: 0.92).setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: -6.2, y: -2.8, width: 12.4, height: 5.6))
            ring.lineWidth = 1.4
            ring.stroke()
            NSGraphicsContext.restoreGraphicsState()

            // Glowing core
            NSColor(calibratedRed: 125.0 / 255.0, green: 211.0 / 255.0, blue: 252.0 / 255.0, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: NSRect(x: 6.2, y: 6.2, width: 5.6, height: 5.6)).fill()

            // Emerald satellite dot
            NSColor(calibratedRed: 52.0 / 255.0, green: 211.0 / 255.0, blue: 153.0 / 255.0, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: NSRect(x: 12.2, y: 10.6, width: 3.0, height: 3.0)).fill()

            return true
        }
        img.isTemplate = false
        return img
    }

    // MARK: - Menu Actions

    @objc private func onToggleOverlay() {
        if isOverlayShown {
            forceHidden = true
            previewForced = false
        } else {
            forceHidden = false
            previewForced = true
        }
        updateOverlayVisibility(instant: false)
    }

    @objc private func onFocusAgyDefault() {
        windowMonitor.focusAntigravityWindow(windowId: 0)
    }

    @objc private func onFocusSpecificWindow(_ sender: NSMenuItem) {
        let wid = (sender.representedObject as? NSNumber)?.int64Value ?? 0
        windowMonitor.focusAntigravityWindow(windowId: wid)
    }

    @objc private func onModeAuto() {
        config.VisibilityMode = "auto"
        previewForced = false
        config.save()
        syncTrayModeChecks()
        pushInitPayload()
        updateOverlayVisibility(instant: false)
    }

    @objc private func onModeAlways() {
        config.VisibilityMode = "always"
        forceHidden = false
        config.save()
        syncTrayModeChecks()
        pushInitPayload()
        updateOverlayVisibility(instant: false)
    }

    @objc private func onSelectSkin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        config.SkinId = id
        config.save()
        pushInitPayload()
    }

    @objc private func onOpenSkinsFolder() {
        openSkinsFolder()
    }

    private func openSkinsFolder() {
        let skinsDir = (pluginRoot as NSString).appendingPathComponent("skins")
        if FileManager.default.fileExists(atPath: skinsDir) {
            NSWorkspace.shared.open(URL(fileURLWithPath: skinsDir, isDirectory: true))
        }
    }

    @objc private func onSelectLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        config.Language = id
        config.save()
        pushInitPayload()
    }

    @objc private func onDemoWorking() { sendDemoEvent("working") }
    @objc private func onDemoDone() { sendDemoEvent("done") }
    @objc private func onDemoWait5() { sendDemoEvent("wait5") }
    @objc private func onDemoError() { sendDemoEvent("error") }

    @objc private func onToggleLaunchAtLogin() {
        let next = !isLaunchAtLoginEnabled()
        setLaunchAtLogin(next)
        startupMenuItem.state = isLaunchAtLoginEnabled() ? .on : .off
    }

    @objc private func onQuit() {
        shutdownPeri()
    }

    // MARK: - Launch at Login (macOS LaunchAgent)

    private func launchAgentPlistPath() -> String {
        return (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/LaunchAgents/\(PeriConstants.launchAgentLabel).plist")
    }

    private func isLaunchAtLoginEnabled() -> Bool {
        return FileManager.default.fileExists(atPath: launchAgentPlistPath())
    }

    private func setLaunchAtLogin(_ enable: Bool) {
        let path = launchAgentPlistPath()
        let fm = FileManager.default
        if !enable {
            try? fm.removeItem(atPath: path)
            return
        }

        let dir = (path as NSString).deletingLastPathComponent
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: nil)
        }

        let execPath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        let plist: [String: Any] = [
            "Label": PeriConstants.launchAgentLabel,
            "ProgramArguments": [execPath],
            "WorkingDirectory": pluginRoot,
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            PeriConstants.appendLog(source: "host", message: "SetLaunchAtLogin error: \(error.localizedDescription)")
        }
    }

    // MARK: - Shutdown

    func shutdownPeri() {
        guard !isShuttingDown else { return }
        isShuttingDown = true

        ipcServers?.stop()
        focusPollTimer?.invalidate()
        hoverGuardTimer?.invalidate()
        passthroughTimer?.invalidate()
        bgTreePollTimer?.invalidate()
        dragTimer?.invalidate()

        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = globalDragMonitor { NSEvent.removeMonitor(m) }
        if let m = localDragMonitor { NSEvent.removeMonitor(m) }

        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        panel?.orderOut(nil)
        NSApp.terminate(nil)
    }
}
