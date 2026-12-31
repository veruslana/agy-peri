import Foundation

final class ConversationServiceClient {
    private let lock = NSLock()
    private var defaultEndpoint: LsEndpoint?
    private var convEndpoints: [String: LsEndpoint] = [:]
    private var convMetaCache: [String: ConvMeta] = [:]
    private var watchedRootIds = Set<String>()

    private let urlSession: URLSession
    private let workQueue = DispatchQueue(label: "com.veruslana.agy-peri.ls", attributes: .concurrent)

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:] // Never route loopback LS calls through macOS system proxy
        cfg.timeoutIntervalForRequest = 0.45
        cfg.timeoutIntervalForResource = 0.65
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: cfg)

        let env = ProcessInfo.processInfo.environment
        registerEndpoint(
            conversationId: "",
            address: env["ANTIGRAVITY_LS_ADDRESS"],
            token: env["ANTIGRAVITY_CSRF_TOKEN"]
        )
    }

    func registerEndpoint(conversationId: String, address: String?, token: String?) {
        guard let rawAddr = address?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAddr.isEmpty,
              let rawTok = token?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTok.isEmpty else {
            return
        }
        let ep = LsEndpoint(address: rawAddr, token: rawTok)
        lock.lock()
        defaultEndpoint = ep
        if !conversationId.isEmpty {
            convEndpoints[conversationId.lowercased()] = ep
        }
        lock.unlock()
    }

    func getEndpoint(for conversationId: String) -> LsEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        if !conversationId.isEmpty, let ep = convEndpoints[conversationId.lowercased()] {
            return ep
        }
        return defaultEndpoint
    }

    func updateWatchedRoots(_ roots: [String]) -> Bool {
        lock.lock()
        watchedRootIds = Set(roots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let hasAny = !watchedRootIds.isEmpty
        lock.unlock()
        return hasAny
    }

    func snapshotWatchedRoots() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(watchedRootIds)
    }

    static func isRunStateActive(_ runState: String) -> Bool {
        let up = runState.uppercased()
        return up == "RUN_STATE_RUNNING" || up == "RUN_STATE_CANCELLING"
    }

    func enrichEvent(_ ev: inout [String: Any]) {
        guard let rawCid = ev["conversationId"] as? String else { return }
        let cid = rawCid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty, let ep = getEndpoint(for: cid) else { return }

        lock.lock()
        var meta = convMetaCache[cid.lowercased()]
        lock.unlock()

        if meta == nil {
            if let fetched = queryGetConversation(ep: ep, cid: cid, timeoutSec: 0.28) {
                meta = fetched
                lock.lock()
                convMetaCache[cid.lowercased()] = fetched
                if !fetched.rootId.isEmpty {
                    convEndpoints[fetched.rootId.lowercased()] = ep
                }
                lock.unlock()
            }
        }

        if let meta = meta {
            if !meta.parentId.isEmpty { ev["parentConversationId"] = meta.parentId }
            if !meta.rootId.isEmpty { ev["rootConversationId"] = meta.rootId }
            if !meta.title.isEmpty { ev["conversationTitle"] = meta.title }
        }

        let hookName = (ev["hookEventName"] as? String) ?? ""
        if hookName.caseInsensitiveCompare("Stop") == .orderedSame {
            let rootId = (meta != nil && !meta!.rootId.isEmpty) ? meta!.rootId : cid
            if rootId.caseInsensitiveCompare(cid) == .orderedSame {
                if let tree = queryTreeStatus(ep: ep, rootId: rootId, timeoutSec: 0.35) {
                    ev["lsAvailable"] = true
                    ev["lsRootRunning"] = Self.isRunStateActive(tree.rootRunState)
                    ev["lsActiveChildCount"] = tree.activeChildren.count
                    if !tree.activeChildren.isEmpty {
                        ev["lsActiveChildIds"] = tree.activeChildren
                    }
                }
            }
        }
    }

    func verifyIdleAsync(rootId: String, verifySeq: Int64, completion: @escaping ([String: Any]) -> Void) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            var reply: [String: Any] = [
                "type": "sessionTreeStatus",
                "rootId": rootId,
                "verifySeq": verifySeq
            ]
            if let ep = self.getEndpoint(for: rootId),
               let tree = self.queryTreeStatus(ep: ep, rootId: rootId, timeoutSec: 0.40) {
                reply["lsAvailable"] = true
                reply["rootRunState"] = tree.rootRunState
                reply["activeChildCount"] = tree.activeChildren.count
                reply["activeChildIds"] = tree.activeChildren
            } else {
                reply["lsAvailable"] = false
            }
            completion(reply)
        }
    }

    func pollWatchedRootsAsync(onResult: @escaping ([String: Any]) -> Void, onDone: @escaping () -> Void) {
        let snapshot = snapshotWatchedRoots()
        guard !snapshot.isEmpty else {
            onDone()
            return
        }
        workQueue.async { [weak self] in
            defer { onDone() }
            guard let self = self else { return }
            for rootId in snapshot {
                guard let ep = self.getEndpoint(for: rootId) else { continue }
                if let tree = self.queryTreeStatus(ep: ep, rootId: rootId, timeoutSec: 0.40) {
                    let msg: [String: Any] = [
                        "type": "sessionTreeStatus",
                        "rootId": rootId,
                        "lsAvailable": true,
                        "rootRunState": tree.rootRunState,
                        "activeChildCount": tree.activeChildren.count,
                        "activeChildIds": tree.activeChildren
                    ]
                    onResult(msg)
                }
            }
        }
    }

    // MARK: - Synchronous Connect-Protocol HTTP Calls (always called off main thread)

    private func callConversationService(
        ep: LsEndpoint,
        method: String,
        body: [String: Any],
        timeoutSec: TimeInterval
    ) -> [String: Any]? {
        guard let url = URL(string: "http://\(ep.address)/product.v1.ConversationService/\(method)"),
              let bodyData = try? JSONSerialization.data(withJSONObject: body, options: []) else {
            return nil
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(ep.token, forHTTPHeaderField: "x-antigravity-csrf-token")

        let sem = DispatchSemaphore(value: 0)
        var resultDict: [String: Any]?
        let task = urlSession.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return
            }
            resultDict = obj
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeoutSec + 0.08)
        return resultDict
    }

    private func queryGetConversation(ep: LsEndpoint, cid: String, timeoutSec: TimeInterval) -> ConvMeta? {
        guard let data = callConversationService(
            ep: ep,
            method: "GetConversation",
            body: ["conversationId": cid],
            timeoutSec: timeoutSec
        ) else {
            return nil
        }

        var parentId = ""
        var rootId = cid
        var title = ""
        var runState = ""

        if let md = data["metadata"] as? [String: Any] {
            if let p = md["parentConversationId"] as? String {
                parentId = p.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let r = md["rootConversationId"] as? String {
                let trimmed = r.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { rootId = trimmed }
            }
        }
        if let ann = data["annotations"] as? [String: Any],
           let t = ann["title"] as? String {
            title = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let st = data["state"] as? [String: Any],
           let rs = st["runState"] as? String {
            runState = rs.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return ConvMeta(id: cid, parentId: parentId, rootId: rootId, title: title, runState: runState)
    }

    private func queryTreeStatus(
        ep: LsEndpoint,
        rootId: String,
        timeoutSec: TimeInterval
    ) -> (rootRunState: String, activeChildren: [String])? {
        guard let rootMeta = queryGetConversation(ep: ep, cid: rootId, timeoutSec: timeoutSec) else {
            return nil
        }

        var activeChildren: [String] = []
        var visited = Set<String>([rootId.lowercased()])
        var queue: [(id: String, depth: Int)] = [(rootId, 0)]
        var inspected = 0

        while !queue.isEmpty && inspected < 30 {
            let cur = queue.removeFirst()
            if cur.depth >= 3 { continue }

            guard let listResp = callConversationService(
                ep: ep,
                method: "ListConversations",
                body: ["parentConversationId": cur.id, "pageSize": 25],
                timeoutSec: timeoutSec
            ),
            let convs = listResp["conversations"] as? [Any] else {
                continue
            }

            for item in convs {
                guard let c = item as? [String: Any],
                      let rawChildId = c["id"] as? String else { continue }
                let childId = rawChildId.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = childId.lowercased()
                if childId.isEmpty || visited.contains(key) { continue }
                visited.insert(key)
                inspected += 1

                var childRunState = ""
                if let st = c["state"] as? [String: Any],
                   let rs = st["runState"] as? String {
                    childRunState = rs.trimmingCharacters(in: .whitespacesAndNewlines)
                }

                lock.lock()
                if convMetaCache[key] == nil {
                    convMetaCache[key] = ConvMeta(
                        id: childId,
                        parentId: cur.id,
                        rootId: rootId,
                        title: "",
                        runState: childRunState
                    )
                }
                convEndpoints[key] = ep
                lock.unlock()

                if Self.isRunStateActive(childRunState) {
                    activeChildren.append(childId)
                }
                if cur.depth + 1 < 3 {
                    queue.append((childId, cur.depth + 1))
                }
            }
        }

        return (rootMeta.runState, activeChildren)
    }
}
