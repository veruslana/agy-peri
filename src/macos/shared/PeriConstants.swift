import Foundation

enum PeriConstants {
    static let appVersion = "0.2.0"
    static let appName = "Peri"
    static let processName = "agy-peri"
    static let hostBinaryName = "agy-peri"
    static let hookBinaryName = "agy-peri-hook"
    static let dataFolderName = "AgyPeri"
    static let launchAgentLabel = "com.veruslana.agy-peri"

    static let defaultHttpPort = 47891
    static let defaultSkinId = "peri-obsidian"
    static let defaultVisibilityMode = "auto"

    static let configFileName = "config.json"
    static let pendingEventsFileName = "pending_events.jsonl"
    static let logFileName = "peri.log"
    static let lockFileName = "peri.lock"
    static let socketFileName = "peri.sock"

    static let customScheme = "peri"
    static let uiEntryUrl = "peri://local/ui/index.html"
    static let skinsBaseUrlPrefix = "peri://local/skins/"

    static let maxPendingBytes: UInt64 = 256 * 1024
    static let maxLogBytes: UInt64 = 512 * 1024
    static let socketConnectTimeoutMs = 150

    static let antigravityBundleId = "com.google.antigravity"
    static let antigravityProcessToken = "Antigravity"

    static func dataDirectoryPath() -> String {
        let fm = FileManager.default
        let appSupport: String
        if let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            appSupport = dir.appendingPathComponent(dataFolderName, isDirectory: true).path
        } else {
            appSupport = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Application Support/\(dataFolderName)")
        }
        if !fm.fileExists(atPath: appSupport) {
            try? fm.createDirectory(atPath: appSupport, withIntermediateDirectories: true, attributes: nil)
        }
        return appSupport
    }

    /// Returns a Unix domain socket path guaranteed to fit inside sockaddr_un.sun_path (104 bytes on macOS).
    static func socketPath() -> String {
        let preferred = (dataDirectoryPath() as NSString).appendingPathComponent(socketFileName)
        if preferred.utf8.count < 96 {
            return preferred
        }
        let uid = getuid()
        let fallbackDir = "/tmp/agy-peri-\(uid)"
        let fm = FileManager.default
        if !fm.fileExists(atPath: fallbackDir) {
            try? fm.createDirectory(
                atPath: fallbackDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        return (fallbackDir as NSString).appendingPathComponent(socketFileName)
    }

    static func lockFilePath() -> String {
        return (dataDirectoryPath() as NSString).appendingPathComponent(lockFileName)
    }

    static func configFilePath() -> String {
        return (dataDirectoryPath() as NSString).appendingPathComponent(configFileName)
    }

    static func pendingEventsFilePath() -> String {
        return (dataDirectoryPath() as NSString).appendingPathComponent(pendingEventsFileName)
    }

    static func logFilePath() -> String {
        return (dataDirectoryPath() as NSString).appendingPathComponent(logFileName)
    }

    static func appendLog(source: String, message: String) {
        let path = logFilePath()
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: path),
           let size = attrs[.size] as? UInt64,
           size > maxLogBytes {
            try? Data().write(to: URL(fileURLWithPath: path), options: .atomic)
        }

        let formatter = ISO8601DateFormatter()
        let line = "\(formatter.string(from: Date())) [\(source)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if fm.fileExists(atPath: path) {
            if let fh = FileHandle(forWritingAtPath: path) {
                defer { try? fh.close() }
                fh.seekToEndOfFile()
                fh.write(data)
            }
        } else {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    /// JSON-encodes a dictionary without escaping forward slashes, preserving UTF-8 cleanly.
    static func serializeJSON(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        let options: JSONSerialization.WritingOptions = [.withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
