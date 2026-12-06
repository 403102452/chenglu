import Foundation

enum ChengluError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

struct Profile: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var source: String
    var updatedAt: Date
    var isSubscription: Bool
    var managedExitID: String? = nil
    var screeningEnabled:Bool?=nil
    var screenedExitIPv4:String?=nil
    var selectedLine:String?=nil
    var fileName: String { id.uuidString + ".yaml" }
}

struct EventRecord: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var title: String
    var detail: String
}

struct NodeInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let type: String
    var delay: Int?
    var alive: Bool
}

struct Diagnostic: Identifiable, Codable {
    enum Execution:String,Codable {case measured,blocked,requiresConnection,separateTest,unavailable,inconclusive}
    enum Verdict: String, Codable { case pass = "通过", warning = "提醒", unknown = "未检测", fail = "异常", info = "信息" }
    let id: String
    var title: String
    var verdict: Verdict
    var detail: String
    var group: String = "连接"
    var method: String = "状态读取"
    var evidence: [String] = []
    var limitations: String = ""
    var measuredAt: Date = Date()
    var execution:Execution? = nil
    var statusTitle:String {
        switch execution {
        case .blocked:return "检查受阻"
        case .requiresConnection:return "待连接"
        case .separateTest:return "需单独实测"
        case .unavailable:return "未执行 · 缺少条件"
        case .inconclusive:return "已结束 · 未验证"
        case .measured:return verdict == .unknown ? "需补充验证" : verdict.rawValue
        case nil:return verdict.rawValue
        }
    }
}

struct Preferences: Codable {
    var selectedProfileID: UUID?
    var systemProxy = true
    var automaticChecks:Bool?
    var allowLAN = true
    var notifications = false
    var mixedPort = 18790
    var controllerPort = 19090
    var appearance = "system"
    var menuBarShowsSpeed: Bool?
    var onboardingComplete: Bool? // Legacy: was set even when the old guide was skipped.
    var onboardingDismissed: Bool?
    var preparationRoute: String?
}

enum ConnectionPhase: Equatable {
    case disconnected, connecting, connected, disconnecting, paused(Date), failed(String)
    var isConnected: Bool { self == .connected }
    var isBusy: Bool { self == .connecting || self == .disconnecting }
    var title: String {
        switch self {
        case .disconnected: return "准备好，再出发"
        case .connecting: return "正在建立连接"
        case .connected: return "连接已就绪"
        case .disconnecting: return "正在恢复网络设置"
        case .paused: return "连接已暂停"
        case .failed: return "连接需要处理"
        }
    }
}

enum Formatters {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }
    static func rate(_ value: Double) -> String { bytes(Int64(max(0,value))) + "/s" }
}

enum PrivateFiles {
    static func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
    static func write(_ data: Data, to url: URL) throws {
        try directory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

enum ConfigFactory {
    static let choice = "出口选择"
    static let automatic = "自动优选"
    static func make(providerFile: String, mixedPort: Int, controllerPort: Int, secret: String, allowLAN: Bool, healthCheck: Bool = true) throws -> Data {
        guard (1024...65535).contains(mixedPort), (1024...65535).contains(controllerPort), mixedPort != controllerPort else {
            throw ChengluError.message("端口需在 1024–65535 之间，且不能相同。")
        }
        guard secret.count >= 24 else { throw ChengluError.message("控制接口密钥过短。") }
        var rules = [String]()
        if allowLAN { rules += ["IP-CIDR,127.0.0.0/8,DIRECT,no-resolve", "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve", "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve", "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve", "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve"] }
        rules.append("MATCH," + choice)
        let config: [String: Any] = [
            "mixed-port": mixedPort, "bind-address": "127.0.0.1", "allow-lan": false,
            "external-controller": "127.0.0.1:\(controllerPort)", "secret": secret,
            "mode": "rule", "log-level": "silent", "ipv6": false, "find-process-mode": "off",
            "tun": ["enable": false], "dns": ["enable": false],
            "profile": ["store-selected": true],
            "proxy-providers": ["user": ["type": "file", "path": providerFile,
                "override": ["additional-prefix": "节点 / "],
                "health-check": ["enable": healthCheck, "url": "https://www.gstatic.com/generate_204", "interval": 300, "timeout": 5000, "lazy": true]]],
            "proxy-groups": [
                ["name": choice, "type": "select", "proxies": [automatic], "use": ["user"], "empty-fallback": "REJECT"],
                ["name": automatic, "type": "url-test", "use": ["user"], "url": "https://www.gstatic.com/generate_204", "interval": 300, "tolerance": 80, "lazy": true, "empty-fallback": "REJECT"]
            ], "rules": rules
        ]
        // Mihomo 使用 YAML 解析器读取 JSON；YAML 不接受 JSON 的 \/ 转义。
        return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

struct SpeedMeasurement:Codable {
    let measuredAt:Date
    let node:String
    let bytes:Int64
    let seconds:Double
    var context:SpeedContext?=nil
    var direction:SpeedDirection?=nil
    var transferDirection:SpeedDirection{direction ?? .download}
    var megabitsPerSecond:Double{Double(bytes)*8/seconds/1_000_000}
    var valid:Bool{bytes==5_000_000 && seconds.isFinite && seconds>0 && seconds<=20.5 && megabitsPerSecond.isFinite && !node.isEmpty && measuredAt.timeIntervalSince1970.isFinite}
}

struct LocalLineFeedback: Codable, Identifiable {
    var id = UUID().uuidString
    var created = Date()
    var sampleCount: Int
    var switched: Bool
    var exitID: String?
    var deviceID: String?
    var ticketID: String?
}
