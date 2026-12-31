import Foundation
import Darwin

// MARK: - Regex Constants

private let rxSubagentCreatedId = try! NSRegularExpression(
    pattern: #"\\?"conversationId\\?"\s*:\s*\\?"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\\?""#,
    options: []
)

private let rxSenderUuid = try! NSRegularExpression(
    pattern: #"sender=([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?![/\w-])"#,
    options: []
)

private let rxBgTaskStart = try! NSRegularExpression(
    pattern: #"Tool is running as a background task with task id:\s*([A-Za-z0-9_./-]+)"#,
    options: []
)

private let rxBgTaskDone = try! NSRegularExpression(
    pattern: #"Task id \\?"([^"\\]+)\\?" (?:finished|was canceled|was cancelled|exited|failed)|Task \\?"([^"\\]+)\\?" (?:cancelled|canceled|killed)|sender=([0-9a-fA-F-]{36}/task-[0-9]+)"#,
    options: []
)

private let rxCodeFence = try! NSRegularExpression(pattern: #"```[\s\S]*?```"#, options: [])
private let rxMdLink = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\([^\)]+\)"#, options: [])
private let rxMdSymbols = try! NSRegularExpression(pattern: #"[#>*`~_]+"#, options: [])
private let rxWhitespace = try! NSRegularExpression(pattern: #"\s+"#, options: [])

private let asyncLifecycleTools: Set<String> = [
    "invoke_subagent",
    "run_command",
    "run_workflow",
    "swarm",
    "schedule",
    "manage_subagents",
    "manage_task"
]

// MARK: - String Helpers

private func cleanSingleLine(_ raw: String, maxLen: Int) -> String {
    if raw.isEmpty { return "" }
    let range = NSRange(raw.startIndex..., in: raw)
    var s = rxWhitespace.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if s.count > maxLen {
        let prefix = String(s.prefix(max(0, maxLen - 1))).trimmingCharacters(in: .whitespacesAndNewlines)
        s = prefix + "…"
    }
    return s
}

private func cleanMarkdownSnippet(_ raw: String, maxLen: Int) -> String {
    if raw.isEmpty { return "" }
    var s = raw
    s = rxCodeFence.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: " ")
    s = rxMdLink.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
    s = rxMdSymbols.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: " ")
    s = rxWhitespace.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if s.count > maxLen {
        let prefix = String(s.prefix(max(0, maxLen - 1))).trimmingCharacters(in: .whitespacesAndNewlines)
        s = prefix + "…"
    }
    return s
}

private func stringify(_ value: Any?) -> String {
    guard let value = value, !(value is NSNull) else { return "" }
    if let s = value as? String { return s }
    if let n = value as? NSNumber {
        if CFGetTypeID(n) == CFBooleanGetTypeID() {
            return n.boolValue ? "true" : "false"
        }
        return n.stringValue
    }
    return String(describing: value)
}

private func extractToolDetail(toolName: String, toolCall: [String: Any]) -> String {
    guard let args = toolCall["args"] as? [String: Any] else { return "" }
    let priorityKeys = ["focus", "toolSummary", "Path", "CommandLine", "query", "Description", "Role", "Action"]
    for key in priorityKeys {
        if let rawVal = args[key], !(rawVal is NSNull) {
            var val = cleanSingleLine(stringify(rawVal), maxLen: 68)
            if val.isEmpty { continue }
            if key == "Path" {
                let normalized = val.replacingOccurrences(of: "\\", with: "/")
                let base = (normalized as NSString).lastPathComponent
                if !base.isEmpty { val = base }
            }
            return val
        }
    }
    return ""
}

// MARK: - Transcript Inspection

private func inspectTranscriptTail(path: String, into ev: inout [String: Any], extractAsyncState: Bool) {
    guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
    guard let fh = FileHandle(forReadingAtPath: path) else { return }
    defer { try? fh.close() }

    let fileSize = fh.seekToEndOfFile()
    let maxBytes: UInt64 = extractAsyncState ? 256 * 1024 : 48 * 1024
    let toRead = min(fileSize, maxBytes)
    if toRead == 0 { return }

    fh.seek(toFileOffset: fileSize - toRead)
    let tailData = fh.readData(ofLength: Int(toRead))
    let tailText = String(decoding: tailData, as: UTF8.self)
    let lines = tailText
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

    // 1. Backward pass: latest assistant response preview (stops at USER_INPUT)
    for line in lines.reversed() {
        guard line.hasPrefix("{") && line.hasSuffix("}") else { continue }
        if line.contains("\"USER_INPUT\"") { break }
        if !line.contains("\"PLANNER_RESPONSE\"") { continue }

        if let data = line.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let content = obj["content"], !(content is NSNull) {
            let cleaned = cleanMarkdownSnippet(stringify(content), maxLen: 115)
            if cleaned.count >= 4 {
                ev["responsePreview"] = cleaned
                break
            }
        }
    }

    if !extractAsyncState { return }

    // 2. Forward pass: extract spawned subagents & unfinished non-daemon background tasks
    var spawnedChildren: [String] = []
    var spawnedSet = Set<String>() // lowercased keys for case-insensitive dedup
    var completedChildren = Set<String>()
    var completedOriginal: [String: String] = [:]
    var runningBgTasks = Set<String>()
    var prevPlannerHadDaemon = false

    for line in lines {
        guard line.hasPrefix("{") && line.hasSuffix("}") else { continue }

        if line.range(
            of: "All your subagents and background tasks have been stopped due to server restart",
            options: .caseInsensitive
        ) != nil {
            spawnedChildren.removeAll()
            spawnedSet.removeAll()
            completedChildren.removeAll()
            completedOriginal.removeAll()
            runningBgTasks.removeAll()
            prevPlannerHadDaemon = false
            continue
        }

        if line.contains("\"PLANNER_RESPONSE\"") {
            prevPlannerHadDaemon = line.contains("IsDaemon") &&
                (line.range(of: "true", options: .caseInsensitive) != nil)
            continue
        }

        if line.contains("Created the following subagent:") {
            let nsLine = line as NSString
            let matches = rxSubagentCreatedId.matches(in: line, options: [], range: NSRange(location: 0, length: nsLine.length))
            for m in matches where m.numberOfRanges > 1 {
                let cid = nsLine.substring(with: m.range(at: 1))
                let key = cid.lowercased()
                if !spawnedSet.contains(key) {
                    spawnedSet.insert(key)
                    spawnedChildren.append(cid)
                }
                completedChildren.remove(key)
                completedOriginal.removeValue(forKey: key)
            }
        }

        if line.contains("Tool is running as a background task with task id:") && !prevPlannerHadDaemon {
            let nsLine = line as NSString
            if let m = rxBgTaskStart.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)),
               m.numberOfRanges > 1 {
                var tid = nsLine.substring(with: m.range(at: 1))
                let trimSet = CharacterSet(charactersIn: "\\\",.;")
                while let last = tid.unicodeScalars.last, trimSet.contains(last) {
                    tid.removeLast()
                }
                if !tid.isEmpty {
                    runningBgTasks.insert(tid.lowercased())
                }
            }
        }

        if line.contains("\"SYSTEM_MESSAGE\"") ||
            line.range(of: "cancelled", options: .caseInsensitive) != nil ||
            line.range(of: "canceled", options: .caseInsensitive) != nil ||
            line.range(of: "killed", options: .caseInsensitive) != nil {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            let smc = rxSenderUuid.matches(in: line, options: [], range: fullRange)
            for sm in smc where sm.numberOfRanges > 1 {
                let cid = nsLine.substring(with: sm.range(at: 1))
                let key = cid.lowercased()
                if spawnedSet.contains(key) {
                    completedChildren.insert(key)
                    completedOriginal[key] = cid
                }
            }

            let tmc = rxBgTaskDone.matches(in: line, options: [], range: fullRange)
            for tm in tmc {
                var tid = ""
                for idx in 1...3 {
                    if tm.numberOfRanges > idx && tm.range(at: idx).location != NSNotFound {
                        tid = nsLine.substring(with: tm.range(at: idx))
                        break
                    }
                }
                if !tid.isEmpty {
                    runningBgTasks.remove(tid.lowercased())
                }
            }
        }
    }

    if !spawnedChildren.isEmpty {
        ev["spawnedChildren"] = spawnedChildren
    }
    if !completedChildren.isEmpty {
        ev["completedChildren"] = completedChildren.compactMap { completedOriginal[$0] }.sorted()
    }
    ev["activeBgTaskCount"] = runningBgTasks.count
}

// MARK: - Compact Event Builder

private func buildCompactEvent(from src: [String: Any]?, eventName: String) -> [String: Any] {
    var ev: [String: Any] = [
        "ts": Int64(Date().timeIntervalSince1970 * 1000.0),
        "hookEventName": eventName.isEmpty ? "Unknown" : eventName
    ]
    guard let src = src else { return ev }

    let copyKeys = [
        "conversationId", "modelName", "invocationNum", "stepIdx",
        "terminationReason", "fullyIdle", "continuationActive", "error", "cwd"
    ]
    for key in copyKeys {
        if let v = src[key], !(v is NSNull) {
            ev[key] = v
        }
    }

    if let rawUserInput = src["lastUserInput"], !(rawUserInput is NSNull) {
        ev["lastUserInput"] = cleanSingleLine(stringify(rawUserInput), maxLen: 120)
    }

    if let tc = src["toolCall"] as? [String: Any] {
        let toolName = stringify(tc["name"])
        ev["toolName"] = toolName
        ev["toolDetail"] = extractToolDetail(toolName: toolName, toolCall: tc)

        if let args = tc["args"] as? [String: Any] {
            if toolName == "update_focus", let focus = args["focus"], !(focus is NSNull) {
                ev["focusText"] = cleanSingleLine(stringify(focus), maxLen: 90)
            } else if toolName == "update_steps", let steps = args["steps"] as? [Any] {
                var total = 0
                var done = 0
                var currentTitle = ""
                for item in steps {
                    guard let st = item as? [String: Any] else { continue }
                    total += 1
                    let status = stringify(st["status"])
                    let title = stringify(st["title"])
                    if status == "done" || status == "skipped" {
                        done += 1
                    } else if status == "in_progress" && currentTitle.isEmpty {
                        currentTitle = cleanSingleLine(title, maxLen: 64)
                    }
                }
                if total > 0 {
                    ev["stepsTotal"] = total
                    ev["stepsDone"] = done
                    if !currentTitle.isEmpty {
                        ev["currentStep"] = currentTitle
                    }
                }
            }
        }
    }

    if (eventName == "Stop" || eventName == "PreInvocation" || eventName == "PostToolUse"),
       let tpath = src["transcriptPath"] as? String, !tpath.isEmpty {
        let toolNameForScan = stringify(ev["toolName"])
        let needAsyncScan = (eventName == "Stop") ||
            (eventName == "PreInvocation") ||
            (eventName == "PostToolUse" && asyncLifecycleTools.contains(toolNameForScan))
        inspectTranscriptTail(path: tpath, into: &ev, extractAsyncState: needAsyncScan)
    }

    return ev
}

// MARK: - Daemon Detection, IPC & Launch

private func isDaemonRunning() -> Bool {
    let lockPath = PeriConstants.lockFilePath()
    let fd = open(lockPath, O_RDONLY)
    if fd < 0 { return false }
    defer { close(fd) }
    // If LOCK_EX | LOCK_NB fails with EWOULDBLOCK, daemon holds the lock
    if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        flock(fd, LOCK_UN)
        return false
    }
    return errno == EWOULDBLOCK || errno == EAGAIN
}

private func trySendUnixSocket(_ json: String) -> Bool {
    let sockPath = PeriConstants.socketPath()
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return false }
    defer { close(fd) }

    var nosigpipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))

    var tv = timeval(tv_sec: 0, tv_usec: Int32(PeriConstants.socketConnectTimeoutMs * 1000))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
    let pathBytes = Array(sockPath.utf8)
    guard pathBytes.count < maxPathLen else { return false }

    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
            for i in 0..<pathBytes.count {
                cPtr[i] = CChar(bitPattern: pathBytes[i])
            }
            cPtr[pathBytes.count] = 0
        }
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connectRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
            connect(fd, saPtr, addrLen)
        }
    }
    guard connectRes == 0 else { return false }

    let payload = json + "\n"
    guard let data = payload.data(using: .utf8) else { return false }
    return data.withUnsafeBytes { rawBuf -> Bool in
        guard let base = rawBuf.baseAddress else { return false }
        var sent = 0
        while sent < data.count {
            let n = send(fd, base.advanced(by: sent), data.count - sent, 0)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

private func writePendingEvent(_ json: String) {
    let path = PeriConstants.pendingEventsFilePath()
    let fm = FileManager.default
    let lineData = (json + "\n").data(using: .utf8) ?? Data()

    if let attrs = try? fm.attributesOfItem(atPath: path),
       let size = attrs[.size] as? UInt64,
       size > PeriConstants.maxPendingBytes {
        try? lineData.write(to: URL(fileURLWithPath: path), options: .atomic)
        return
    }

    if fm.fileExists(atPath: path) {
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            fh.write(lineData)
        }
    } else {
        try? lineData.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

private func tryStartDaemon() {
    let execUrl = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    let binDir = execUrl.deletingLastPathComponent()
    let hostBin = binDir.appendingPathComponent(PeriConstants.hostBinaryName)
    guard FileManager.default.isExecutableFile(atPath: hostBin.path) else { return }

    let workDir = binDir.deletingLastPathComponent()
    let proc = Process()
    proc.executableURL = hostBin
    proc.currentDirectoryURL = workDir
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
    } catch {
        PeriConstants.appendLog(source: "hook", message: "Failed to start daemon: \(error.localizedDescription)")
    }
}

// MARK: - Main Entrypoint

private func runMain() {
    var hookEventName = ""

    let isDryRun = CommandLine.arguments.dropFirst().contains { $0.caseInsensitiveCompare("--dry-run") == .orderedSame }

    let rawData: Data
    if isatty(STDIN_FILENO) == 0 {
        rawData = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        rawData = Data()
    }

    var payload: [String: Any]? = nil
    if !rawData.isEmpty {
        do {
            let parsed = try JSONSerialization.jsonObject(with: rawData, options: [])
            payload = parsed as? [String: Any]
        } catch {
            PeriConstants.appendLog(source: "hook", message: "JSON parse failed: \(error.localizedDescription)")
            payload = nil
        }
    }

    if let p = payload, let name = p["hookEventName"], !(name is NSNull) {
        hookEventName = stringify(name)
    }

    let compact = buildCompactEvent(from: payload, eventName: hookEventName)
    if let compactJson = PeriConstants.serializeJSON(compact) {
        if isDryRun {
            if let errData = compactJson.data(using: .utf8) {
                FileHandle.standardError.write(errData)
            }
        } else {
            // Attach local Language Server endpoint ONLY for in-memory Unix socket IPC
            // (never written to pending_events.jsonl on disk and never emitted in --dry-run).
            var socketJson = compactJson
            let env = ProcessInfo.processInfo.environment
            if let lsAddr = env["ANTIGRAVITY_LS_ADDRESS"], !lsAddr.isEmpty,
               let lsToken = env["ANTIGRAVITY_CSRF_TOKEN"], !lsToken.isEmpty {
                var envelope = compact
                envelope["_lsAddr"] = lsAddr
                envelope["_lsToken"] = lsToken
                if let envJson = PeriConstants.serializeJSON(envelope) {
                    socketJson = envJson
                }
            }

            if !isDaemonRunning() {
                writePendingEvent(compactJson)
                tryStartDaemon()
            } else if !trySendUnixSocket(socketJson) {
                writePendingEvent(compactJson)
            }
        }
    }

    // Emit strictly valid protojson hook response so Antigravity is never blocked
    let response: String
    if hookEventName.caseInsensitiveCompare("Stop") == .orderedSame {
        response = "{\"decision\":\"stop\"}"
    } else if hookEventName.caseInsensitiveCompare("PreToolUse") == .orderedSame {
        response = "{\"decision\":\"allow\"}"
    } else {
        response = "{}"
    }

    if let outData = response.data(using: .utf8) {
        FileHandle.standardOutput.write(outData)
    }
}

@main
enum HookBridgeMain {
    static func main() {
        runMain()
    }
}
