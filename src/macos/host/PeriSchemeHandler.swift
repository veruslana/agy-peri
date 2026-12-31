import Foundation
import WebKit

final class PeriSchemeHandler: NSObject, WKURLSchemeHandler {
    private let uiRoot: URL
    private let skinsRoot: URL

    init(pluginRoot: String) {
        let base = URL(fileURLWithPath: pluginRoot, isDirectory: true).standardizedFileURL
        self.uiRoot = base.appendingPathComponent("ui", isDirectory: true).standardizedFileURL
        self.skinsRoot = base.appendingPathComponent("skins", isDirectory: true).standardizedFileURL
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            finishError(urlSchemeTask, status: 400)
            return
        }

        // Expected paths: /ui/<file> or /skins/<folder>/<file>
        let rawPath = url.path
        let targetFile: URL?
        let allowedRoot: URL

        if rawPath.hasPrefix("/ui/") {
            let rel = String(rawPath.dropFirst("/ui/".count))
            allowedRoot = uiRoot
            targetFile = uiRoot.appendingPathComponent(rel).standardizedFileURL
        } else if rawPath.hasPrefix("/skins/") {
            let rel = String(rawPath.dropFirst("/skins/".count))
            allowedRoot = skinsRoot
            targetFile = skinsRoot.appendingPathComponent(rel).standardizedFileURL
        } else {
            finishError(urlSchemeTask, status: 404)
            return
        }

        guard let fileURL = targetFile,
              fileURL.path.hasPrefix(allowedRoot.path + "/"),
              FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            finishError(urlSchemeTask, status: 404)
            return
        }

        let mime = mimeType(for: fileURL.pathExtension.lowercased())

        // Support Range requests (required by WebKit for <video> skin playback)
        if let rangeHeader = urlSchemeTask.request.value(forHTTPHeaderField: "Range"),
           let byteRange = parseByteRange(rangeHeader, totalLength: data.count) {
            let slice = data.subdata(in: byteRange.lowerBound..<(byteRange.upperBound + 1))
            let headers: [String: String] = [
                "Content-Type": mime,
                "Content-Length": "\(slice.count)",
                "Content-Range": "bytes \(byteRange.lowerBound)-\(byteRange.upperBound)/\(data.count)",
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-cache",
                "Access-Control-Allow-Origin": "*"
            ]
            if let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers) {
                urlSchemeTask.didReceive(resp)
                urlSchemeTask.didReceive(slice)
                urlSchemeTask.didFinish()
                return
            }
        }

        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": "\(data.count)",
            "Accept-Ranges": "bytes",
            "Cache-Control": "no-cache",
            "Access-Control-Allow-Origin": "*"
        ]
        if let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            urlSchemeTask.didReceive(resp)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } else {
            let fallback = URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
            urlSchemeTask.didReceive(fallback)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Synchronous in-memory file delivery; nothing to cancel.
    }

    private func finishError(_ task: WKURLSchemeTask, status: Int) {
        if let url = task.request.url,
           let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
               "Content-Type": "text/plain; charset=utf-8",
               "Content-Length": "0"
           ]) {
            task.didReceive(resp)
            task.didFinish()
        } else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist, userInfo: nil))
        }
    }

    private func parseByteRange(_ header: String, totalLength: Int) -> ClosedRange<Int>? {
        guard totalLength > 0, header.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst("bytes=".count).split(separator: ",").first ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            guard let suffix = Int(endStr), suffix > 0 else { return nil }
            let start = max(0, totalLength - suffix)
            return start...(totalLength - 1)
        }
        guard let start = Int(startStr), start >= 0, start < totalLength else { return nil }
        let end: Int
        if endStr.isEmpty {
            end = totalLength - 1
        } else if let parsedEnd = Int(endStr) {
            end = min(totalLength - 1, parsedEnd)
        } else {
            return nil
        }
        guard start <= end else { return nil }
        return start...end
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "jpg", "jpeg": return "image/jpeg"
        case "webm": return "video/webm"
        case "mp4": return "video/mp4"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}
