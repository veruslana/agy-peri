import Foundation
import Darwin

final class PeriIpcServers {
    typealias IncomingHandler = (_ rawJson: String, _ allowControlCommands: Bool) -> Void

    private let httpPort: Int
    private let onIncoming: IncomingHandler
    private let queue = DispatchQueue(label: "com.veruslana.agy-peri.ipc", attributes: .concurrent)

    private var unixListenFd: Int32 = -1
    private var httpListenFd: Int32 = -1
    private var stopped = false
    private let stateLock = NSLock()

    init(httpPort: Int, onIncoming: @escaping IncomingHandler) {
        self.httpPort = (httpPort > 1024 && httpPort <= 65535) ? httpPort : PeriConstants.defaultHttpPort
        self.onIncoming = onIncoming
    }

    func start() {
        startUnixSocketServer()
        startLoopbackHttpServer()
    }

    func stop() {
        stateLock.lock()
        stopped = true
        let ufd = unixListenFd
        let hfd = httpListenFd
        unixListenFd = -1
        httpListenFd = -1
        stateLock.unlock()

        if ufd >= 0 {
            shutdown(ufd, SHUT_RDWR)
            close(ufd)
        }
        if hfd >= 0 {
            shutdown(hfd, SHUT_RDWR)
            close(hfd)
        }
        unlink(PeriConstants.socketPath())
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    // MARK: - Unix Domain Socket Server (Local Hook Bridge)

    private func startUnixSocketServer() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let sockPath = PeriConstants.socketPath()
            unlink(sockPath)

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                PeriConstants.appendLog(source: "host", message: "Unix socket creation failed: errno=\(errno)")
                return
            }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
            let bytes = Array(sockPath.utf8)
            guard bytes.count < maxLen else {
                close(fd)
                PeriConstants.appendLog(source: "host", message: "Unix socket path too long: \(sockPath)")
                return
            }
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                    for i in 0..<bytes.count {
                        cPtr[i] = CChar(bitPattern: bytes[i])
                    }
                    cPtr[bytes.count] = 0
                }
            }

            let bindRes = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindRes == 0 else {
                let err = errno
                close(fd)
                PeriConstants.appendLog(source: "host", message: "Unix socket bind failed at \(sockPath): errno=\(err)")
                return
            }

            chmod(sockPath, 0o600)

            guard listen(fd, 32) == 0 else {
                let err = errno
                close(fd)
                PeriConstants.appendLog(source: "host", message: "Unix socket listen failed: errno=\(err)")
                return
            }

            self.stateLock.lock()
            self.unixListenFd = fd
            self.stateLock.unlock()

            while !self.isStopped() {
                let clientFd = accept(fd, nil, nil)
                if clientFd < 0 {
                    if errno == EINTR { continue }
                    if self.isStopped() { break }
                    usleep(50_000)
                    continue
                }
                self.queue.async {
                    self.handleUnixClient(clientFd)
                }
            }
        }
    }

    private func handleUnixClient(_ clientFd: Int32) {
        defer { close(clientFd) }
        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while data.count < 512 * 1024 {
            let n = recv(clientFd, &buf, buf.count, 0)
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
        }

        let text = String(decoding: data, as: UTF8.self)
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                onIncoming(trimmed, true)
            }
        }
    }

    // MARK: - Loopback HTTP Server (127.0.0.1:<port> for Remote SSH Forwarding)

    private func startLoopbackHttpServer() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                PeriConstants.appendLog(source: "host", message: "Loopback HTTP socket failed: errno=\(errno)")
                return
            }

            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(self.httpPort).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bindRes = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                let err = errno
                close(fd)
                PeriConstants.appendLog(
                    source: "host",
                    message: "Loopback HTTP bridge on 127.0.0.1:\(self.httpPort) unavailable (local Unix socket still active): errno=\(err)"
                )
                return
            }

            guard listen(fd, 32) == 0 else {
                let err = errno
                close(fd)
                PeriConstants.appendLog(source: "host", message: "Loopback HTTP listen failed: errno=\(err)")
                return
            }

            self.stateLock.lock()
            self.httpListenFd = fd
            self.stateLock.unlock()

            while !self.isStopped() {
                let clientFd = accept(fd, nil, nil)
                if clientFd < 0 {
                    if errno == EINTR { continue }
                    if self.isStopped() { break }
                    usleep(50_000)
                    continue
                }
                self.queue.async {
                    self.handleHttpClient(clientFd)
                }
            }
        }
    }

    private func handleHttpClient(_ clientFd: Int32) {
        defer { close(clientFd) }

        var nosigpipe: Int32 = 1
        setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var all = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        var headerEnd = -1
        var contentLength = 0
        var requestLine = ""
        var sentContinue = false
        let sep = Data([13, 10, 13, 10]) // \r\n\r\n

        while all.count < 256 * 1024 {
            let n = recv(clientFd, &buf, buf.count, 0)
            if n <= 0 { break }
            all.append(contentsOf: buf[0..<n])

            if headerEnd < 0, let range = all.range(of: sep) {
                headerEnd = range.upperBound
                let headersData = all[all.startIndex..<range.lowerBound]
                let headersStr = String(decoding: headersData, as: UTF8.self)
                let lines = headersStr.components(separatedBy: "\r\n")
                requestLine = lines.first ?? ""

                for line in lines.dropFirst() {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-length:") {
                        let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                        contentLength = Int(val) ?? 0
                    } else if !sentContinue && lower.hasPrefix("expect:") && lower.contains("100-continue") {
                        sentContinue = true
                        let cont = "HTTP/1.1 100 Continue\r\n\r\n"
                        sendAll(clientFd, Data(cont.utf8))
                    }
                }
            }

            if headerEnd >= 0 && (all.count - headerEnd) >= contentLength {
                break
            }
        }

        let parts = requestLine.split(separator: " ")
        let method = parts.count >= 1 ? parts[0].uppercased() : ""
        var reqPath = parts.count >= 2 ? String(parts[1]) : ""
        if let qIdx = reqPath.firstIndex(of: "?") {
            reqPath = String(reqPath[..<qIdx])
        }

        if method == "GET" && (reqPath == "/health" || reqPath == "/") {
            let body = "{\"ok\":true,\"app\":\"agy-peri\",\"port\":\(httpPort)}"
            writeHttpJsonResponse(clientFd, status: "200 OK", jsonBody: body)
            return
        }

        if method == "POST" && (reqPath == "/event" || reqPath == "/") {
            if headerEnd >= 0 && headerEnd <= all.count {
                let available = all.count - headerEnd
                let bodyLen = contentLength > 0 ? min(available, contentLength) : available
                let bodySlice = all[headerEnd..<(headerEnd + bodyLen)]
                let bodyStr = String(decoding: bodySlice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if bodyStr.hasPrefix("{") {
                    onIncoming(bodyStr, false)
                    writeHttpJsonResponse(clientFd, status: "200 OK", jsonBody: "{}")
                    return
                }
            }
            writeHttpJsonResponse(clientFd, status: "400 Bad Request", jsonBody: "{\"error\":\"invalid_json\"}")
            return
        }

        writeHttpJsonResponse(clientFd, status: "404 Not Found", jsonBody: "{\"error\":\"not_found\"}")
    }

    private func writeHttpJsonResponse(_ fd: Int32, status: String, jsonBody: String) {
        let bodyBytes = Data(jsonBody.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyBytes)
        sendAll(fd, response)
    }

    private func sendAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    // MARK: - Pending Events File Drain & Static Control Sender

    static func drainPendingEvents(handler: IncomingHandler) {
        let path = PeriConstants.pendingEventsFilePath()
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return }

        let drainingPath = path + ".draining"
        try? fm.removeItem(atPath: drainingPath)
        do {
            try fm.moveItem(atPath: path, toPath: drainingPath)
            let data = try Data(contentsOf: URL(fileURLWithPath: drainingPath))
            try? fm.removeItem(atPath: drainingPath)
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    handler(trimmed, true)
                }
            }
        } catch {
            PeriConstants.appendLog(source: "host", message: "DrainPendingEvents error: \(error.localizedDescription)")
        }
    }

    static func sendControlCommand(_ json: String) -> Bool {
        let sockPath = PeriConstants.socketPath()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return false }
        defer { close(fd) }

        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(sockPath.utf8)
        guard bytes.count < maxLen else { return false }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for i in 0..<bytes.count {
                    cPtr[i] = CChar(bitPattern: bytes[i])
                }
                cPtr[bytes.count] = 0
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else { return false }

        let payload = Data((json + "\n").utf8)
        return payload.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var sent = 0
            while sent < payload.count {
                let n = send(fd, base.advanced(by: sent), payload.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}
