import Foundation

/// Exact JSON schema shared with ui/app.js (PascalCase keys match Windows PeriConfig 1:1).
struct PeriConfig: Codable {
    var Left: Double = 0
    var Top: Double = 0
    var HasPosition: Bool = false
    var VisibilityMode: String = PeriConstants.defaultVisibilityMode
    var SkinId: String = PeriConstants.defaultSkinId
    var Language: String = ""
    var Muted: Bool = false
    var Milestones: [Int] = [5, 10, 20]
    var HttpPort: Int = PeriConstants.defaultHttpPort

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        Left = (try? c.decode(Double.self, forKey: .Left)) ?? 0
        Top = (try? c.decode(Double.self, forKey: .Top)) ?? 0
        HasPosition = (try? c.decode(Bool.self, forKey: .HasPosition)) ?? false
        let vis = (try? c.decode(String.self, forKey: .VisibilityMode)) ?? ""
        VisibilityMode = vis.isEmpty ? PeriConstants.defaultVisibilityMode : vis
        let skin = (try? c.decode(String.self, forKey: .SkinId)) ?? ""
        SkinId = skin.isEmpty ? PeriConstants.defaultSkinId : skin
        Language = (try? c.decode(String.self, forKey: .Language)) ?? ""
        Muted = (try? c.decode(Bool.self, forKey: .Muted)) ?? false
        let ms = (try? c.decode([Int].self, forKey: .Milestones)) ?? []
        Milestones = ms.isEmpty ? [5, 10, 20] : ms
        let port = (try? c.decode(Int.self, forKey: .HttpPort)) ?? PeriConstants.defaultHttpPort
        HttpPort = (port > 1024 && port <= 65535) ? port : PeriConstants.defaultHttpPort
    }

    func toDictionary() -> [String: Any] {
        return [
            "Left": Left,
            "Top": Top,
            "HasPosition": HasPosition,
            "VisibilityMode": VisibilityMode,
            "SkinId": SkinId,
            "Language": Language,
            "Muted": Muted,
            "Milestones": Milestones,
            "HttpPort": HttpPort
        ]
    }

    static func load() -> PeriConfig {
        let path = PeriConstants.configFilePath()
        guard FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return PeriConfig()
        }
        do {
            return try JSONDecoder().decode(PeriConfig.self, from: data)
        } catch {
            PeriConstants.appendLog(source: "host", message: "LoadConfig error: \(error.localizedDescription)")
            return PeriConfig()
        }
    }

    func save() {
        let path = PeriConstants.configFilePath()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(self)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            PeriConstants.appendLog(source: "host", message: "SaveConfig error: \(error.localizedDescription)")
        }
    }
}

struct LsEndpoint {
    let address: String
    let token: String
}

struct ConvMeta {
    let id: String
    let parentId: String
    let rootId: String
    let title: String
    let runState: String
}

struct AgyWindowInfo {
    let windowId: Int64
    let pid: pid_t
    let rawTitle: String
    let title: String
    let hostType: String
    let hostName: String
    let minimized: Bool
    let active: Bool

    func toDictionary() -> [String: Any] {
        return [
            "hwnd": windowId,
            "rawTitle": rawTitle,
            "title": title,
            "hostType": hostType,
            "hostName": hostName,
            "minimized": minimized,
            "active": active
        ]
    }
}
