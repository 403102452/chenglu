import Foundation
import Security
import LocalAuthentication
import SystemConfiguration

enum Paths {
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["CHENGLU_HOME"] { return URL(fileURLWithPath: override) }
        let name = Bundle.main.object(forInfoDictionaryKey:"ChengluValidation") as? Bool == true ? "ChengluValidation" : "Chenglu"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }
    static var profiles: URL { root.appendingPathComponent("profiles") }
    static var runtime: URL { root.appendingPathComponent("runtime") }
    static var engine: URL { Bundle.main.url(forResource: "mihomo", withExtension: nil)! }
    static var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ChengluHelper") }
    static var proxyMarker: URL { root.appendingPathComponent("system-proxy-active") }
}

enum KeychainStore {
    private static let session=SessionCredentials()
    private static let reader=BoundedCredentialRead()
    // This marker grants no access: it only avoids a speculative legacy
    // Keychain decryption after the executable changes. macOS still checks ACLs.
    private static var buildIdentity:String {Bundle.main.object(forInfoDictionaryKey:"ChengluSourceSHA256") as? String ?? "unknown"}
    private static func consentKey(_ id:UUID)->String {"saved-credential-approved-build."+id.uuidString}
    private static func recordSuccessfulRead(_ id:UUID){UserDefaults.standard.set(buildIdentity,forKey:consentKey(id))}
    static func readSavedAccount(_ id:UUID,allowInteraction:Bool)async throws->String {
        guard allowInteraction || UserDefaults.standard.string(forKey:consentKey(id))==buildIdentity else{throw SavedCredentialAccessError()}
        do{return try await reader.read(id,timeout:allowInteraction ? 90 : 8){try get(id,allowInteraction:allowInteraction)}}
        catch {if case CredentialReadWait.timedOut=error {UserDefaults.standard.removeObject(forKey:consentKey(id))};throw error}
    }
    static func set(_ value: String, for id: UUID) throws {
        try session.write(value,for:id) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.fengyu.chenglu.subscription", kSecAttrAccount as String: id.uuidString]
        let bytes=Data(value.utf8)
        let updated=SecItemUpdate(query as CFDictionary,[kSecValueData as String:bytes] as CFDictionary)
        if updated==errSecSuccess{return}
        guard updated==errSecItemNotFound else{throw ChengluError.message("凭据未能更新到钥匙串，原记录保留。")}
        var item = query; item[kSecValueData as String] = bytes
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ChengluError.message("凭据无法保存到钥匙串。") }
        }
        recordSuccessfulRead(id)
    }
    static func get(_ id: UUID, allowInteraction:Bool=false) throws -> String {
        return try session.read(id,allowInteraction:allowInteraction) {
        var wasAllowed=DarwinBoolean(true)
        if !allowInteraction{SecKeychainGetUserInteractionAllowed(&wasAllowed);SecKeychainSetUserInteractionAllowed(false)}
        defer{if !allowInteraction{SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue)}}
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.fengyu.chenglu.subscription", kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        if !allowInteraction {let context=LAContext();context.interactionNotAllowed=true;query[kSecUseAuthenticationContext as String]=context}
        var result: CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary, &result)
        if status==errSecItemNotFound{throw ChengluError.message("本机保存的凭据已丢失，请联系商家恢复绑定。原激活码仍绑定此电脑。")}
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw SavedCredentialAccessError() }
        recordSuccessfulRead(id)
        return value
        }
    }
    static func delete(_ id: UUID) {
        session.remove(id) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.fengyu.chenglu.subscription", kSecAttrAccount as String: id.uuidString] as CFDictionary)
        }
        UserDefaults.standard.removeObject(forKey:consentKey(id))
    }
}

struct SavedCredentialAccessError:LocalizedError {
    var errorDescription:String? {"请点“允许读取已保存账号”，在 macOS 提示中允许澄路访问钥匙串。无需再次输入激活码。"}
}

struct ProcessResult { let status: Int32; let output: String }

enum Runner {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 15) async throws -> ProcessResult {
        try await Task.detached(priority: .userInitiated) {
            let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
            // 临时输出文件避免子进程在 pipe 写满后与 waitUntilExit 相互等待。
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-process-" + UUID().uuidString)
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close(); try? FileManager.default.removeItem(at: file) }
            process.standardOutput = output; process.standardError = output
            try process.run()
            let end = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < end { try await Task.sleep(nanoseconds: 50_000_000) }
            if process.isRunning {
                process.terminate(); try await Task.sleep(nanoseconds: 200_000_000)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw ChengluError.message("操作超时，请检查配置或重试。")
            }
            // isRunning is already false. Avoid a second run-loop wait after exit;
            // Foundation can otherwise stall background diagnostic tasks.
            let reader = try FileHandle(forReadingFrom: file); defer { try? reader.close() }
            let data = try reader.read(upToCount: 64 * 1024) ?? Data()
            return ProcessResult(status: process.terminationStatus, output: String(data: data, encoding: .utf8) ?? "")
        }.value
    }

    static func authorizeProxy(_ action: String, port: Int = 0) async throws {
        let script = """
        on run argv
          set cmd to quoted form of item 1 of argv
          repeat with arg in rest of argv
            set cmd to cmd & " " & quoted form of arg
          end repeat
          return do shell script cmd with administrator privileges
        end run
        """
        let result = try await run("/usr/bin/osascript", ["-e", script, Paths.helper.path, action, String(getuid()), String(port)], timeout: 180)
        guard result.status == 0 else {
            if result.output.contains("-128") || result.output.contains("User canceled") { throw ChengluError.message("已取消管理员授权，系统代理未完成调整。") }
            // 辅助程序只输出受控的操作错误，不含节点、订阅或系统原代理地址。
            let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ChengluError.message(message.isEmpty ? "系统代理调整失败，请使用网络恢复工具。" : String(message.prefix(350)))
        }
    }
}

final class APIClient {
    let port: Int
    let secret: String
    private let session: URLSession
    private var guardService = false
    convenience init(guardService: Bool) {self.init(port:0,secret:"");self.guardService=guardService}
    init(port: Int, secret: String) {
        self.port = port; self.secret = secret
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        session = URLSession(configuration: config)
    }
    func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, query: [URLQueryItem] = []) async throws -> [String: Any] {
        if guardService {
            var payload:[String:Any] = ["action":"engine","path":path,"method":method]
            if let body {payload["body"]=body}
            return try await ProtectionBridge.request(payload)
        }
        var components = URLComponents(string: "http://127.0.0.1:\(port)" + path)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!); request.httpMethod = method
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw ChengluError.message("连接内核未能完成请求。") }
        if data.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ChengluError.message("连接内核返回了无法识别的数据。") }
        return object
    }
    static func segment(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%")))!
    }
}

enum SystemProxy {
    static var current: [String: Any] { SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:] }
    static func ours(port: Int) -> Bool { ProxyPlan.isOwned(current, port: port) }
    static func fullyApplied(port: Int) -> Bool { ProxyPlan.isFullyApplied(current, port: port) }
    static func hasOther(port: Int) -> Bool {
        let config = current
        return ["HTTP", "HTTPS", "SOCKS"].contains { prefix in
            (config[prefix + "Enable"] as? NSNumber)?.intValue == 1 &&
                !(config[prefix + "Proxy"] as? String == "127.0.0.1" && (config[prefix + "Port"] as? NSNumber)?.intValue == port)
        } || (config["ProxyAutoConfigEnable"] as? NSNumber)?.intValue == 1 || (config["ProxyAutoDiscoveryEnable"] as? NSNumber)?.intValue == 1
    }
}

enum SubscriptionLoader {
    static func download(_ text: String) async throws -> Data {
        guard let url = URL(string: text), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw ChengluError.message("订阅需要使用 HTTPS 地址。单个节点链接请粘贴到“节点 / 配置”中。")
        }
        var request = URLRequest(url: url); request.timeoutInterval = 25
        request.setValue("Clash.Meta/Chenglu", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), response.url?.scheme == "https" else {
            throw ChengluError.message("订阅下载失败，请确认地址有效、可访问，且没有跳转到 HTTP。")
        }
        guard response.expectedContentLength <= ProfileImporter.maximumBytes else { throw ChengluError.message("订阅超过 4 MB，已停止下载。") }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > ProfileImporter.maximumBytes { throw ChengluError.message("订阅超过 4 MB，已停止下载。") }
        }
        return try ProfileImporter.normalize(data)
    }
}
