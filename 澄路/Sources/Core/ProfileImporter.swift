import Foundation

enum ProfileImporter {
    static let maximumBytes = 4 * 1024 * 1024

    static func normalize(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maximumBytes else { throw ChengluError.message("配置为空或超过 4 MB。") }
        guard var text = String(data: data, encoding: .utf8) else { throw ChengluError.message("配置需要使用 UTF-8 编码。") }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://"), !text.contains("proxies:"), !text.hasPrefix("{") {
            if let decoded = decodeBase64(text), let value = String(data: decoded, encoding: .utf8), value.contains("://") { text = value }
        }
        let links = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let first = links.first, ["ss://", "vmess://", "vless://", "trojan://", "hysteria2://", "hy2://", "socks5://", "http://", "https://"].contains(where: { first.hasPrefix($0) }) {
            var nodes = [[String: Any]]()
            var names = Set<String>()
            for (i, link) in links.enumerated() {
                var node = try parseLink(link)
                let base = (node["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "线路 \(i+1)"
                var name = String(base.prefix(100)); var suffix = 2
                while names.contains(name) { name = String(base.prefix(90)) + " (\(suffix))"; suffix += 1 }
                names.insert(name); node["name"] = name; nodes.append(node)
            }
            return try JSONSerialization.data(withJSONObject: ["proxies": nodes], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        // 只作为节点 provider 交给内核解析；从不把外部 YAML 当运行配置执行。
        if text.hasPrefix("{") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let proxies = object["proxies"] as? [[String: Any]], !proxies.isEmpty else {
                throw ChengluError.message("JSON 中没有 proxies 节点列表。")
            }
            return try JSONSerialization.data(withJSONObject: ["proxies": proxies], options: [.prettyPrinted, .withoutEscapingSlashes])
        }
        guard text.range(of: #"(?m)^proxies\s*:"#, options: .regularExpression) != nil else {
            throw ChengluError.message("请导入包含 proxies 的 Clash/Mihomo 配置，或 SS、VMess、VLESS、Trojan、Hysteria2、SOCKS5 节点链接。仅含远程 proxy-providers 的配置需先导出实际节点。")
        }
        return Data(text.utf8)
    }

    static func decodeBase64(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").filter { !$0.isWhitespace }
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        return Data(base64Encoded: s)
    }

    static func parseLink(_ link: String) throws -> [String: Any] {
        let malformed = ChengluError.message("节点链接格式不正确；请检查协议、服务器、端口及凭据。")
        if link.hasPrefix("vmess://") {
            guard let bytes = decodeBase64(String(link.dropFirst(8))), let obj = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let host = obj["add"] as? String, !host.isEmpty, let uuid = obj["id"] as? String, UUID(uuidString: uuid) != nil,
                  let port = Int(String(describing: obj["port"] ?? "")), (1...65535).contains(port) else { throw malformed }
            let network = obj["net"] as? String ?? "tcp"
            guard ["tcp", "ws", "grpc"].contains(network) else { throw ChengluError.message("该 VMess 传输暂不支持，请改用 Clash 配置导入。") }
            var node: [String: Any] = ["name": obj["ps"] as? String ?? host, "type": "vmess", "server": host, "port": port, "uuid": uuid,
                "alterId": Int(String(describing: obj["aid"] ?? "0")) ?? 0, "cipher": obj["scy"] as? String ?? "auto", "udp": true]
            let tls = (obj["tls"] as? String) == "tls"; node["tls"] = tls
            if tls { node["servername"] = obj["sni"] as? String ?? obj["host"] as? String ?? host }
            if network == "ws" { node["network"] = "ws"; node["ws-opts"] = ["path": obj["path"] as? String ?? "/", "headers": ["Host": obj["host"] as? String ?? host]] }
            if network == "grpc" { node["network"] = "grpc"; node["grpc-opts"] = ["grpc-service-name": obj["path"] as? String ?? ""] }
            return node
        }
        if link.hasPrefix("ss://") {
            let full = String(link.dropFirst(5)); let fragment = full.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            var address = String(fragment[0]); let name = fragment.count > 1 ? String(fragment[1]).removingPercentEncoding ?? String(fragment[1]) : "Shadowsocks"
            if address.contains("?plugin=") { throw ChengluError.message("带插件的 SS 节点请使用 Clash/Mihomo 配置导入。") }
            address = address.components(separatedBy: "?")[0].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !address.contains("@"), let bytes = decodeBase64(address), let decoded = String(data: bytes, encoding: .utf8) { address = decoded }
            guard let at = address.lastIndex(of: "@") else { throw malformed }
            let rawAuth = String(address[..<at]); let auth: String
            if let decoded = decodeBase64(rawAuth), let s = String(data: decoded, encoding: .utf8), s.contains(":") { auth = s }
            else { auth = rawAuth.removingPercentEncoding ?? rawAuth }
            let fields = auth.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty,
                  let u = URLComponents(string: "socks5://" + String(address[address.index(after: at)...])),
                  let host = u.host, !host.isEmpty, let port = u.port, (1...65535).contains(port) else { throw malformed }
            return ["name": name, "type": "ss", "server": host, "port": port, "cipher": String(fields[0]), "password": String(fields[1]), "udp": true]
        }
        guard let u = URLComponents(string: link), let scheme = u.scheme?.lowercased(), let host = u.host, !host.isEmpty,
              let port = u.port, (1...65535).contains(port) else { throw malformed }
        var q: [String: String] = [:]; u.queryItems?.forEach { q[$0.name] = $0.value ?? "" }
        var node: [String: Any] = ["name": u.fragment ?? host, "server": host, "port": port, "udp": true]
        switch scheme {
        case "vless":
            guard let uuid = u.user, UUID(uuidString: uuid) != nil else { throw malformed }
            node["type"] = "vless"; node["uuid"] = uuid
            if let flow = q["flow"], !flow.isEmpty { node["flow"] = flow }
        case "trojan", "hysteria2", "hy2":
            guard let user = u.user, !user.isEmpty else { throw malformed }
            node["type"] = scheme == "hy2" ? "hysteria2" : scheme
            node["password"] = user + (u.password.map { ":" + $0 } ?? "")
            if scheme != "trojan" {
                if let obfs = q["obfs"] { node["obfs"] = obfs }
                if let pass = q["obfs-password"] { node["obfs-password"] = pass }
            }
        case "socks5", "http", "https":
            node["type"] = scheme == "socks5" ? "socks5" : "http"
            if let user = u.user { node["username"] = user }
            if let pass = u.password { node["password"] = pass }
            if scheme == "https" { node["tls"] = true }
            return node
        default: throw ChengluError.message("不支持这个节点协议，请使用 Clash/Mihomo 配置导入。")
        }
        let secure = scheme != "vless" || ["tls", "reality"].contains(q["security"] ?? "")
        node["tls"] = secure
        if secure {
            node[scheme == "vless" ? "servername" : "sni"] = q["sni"] ?? q["peer"] ?? host
            node["skip-cert-verify"] = q["insecure"] == "1" || q["allowInsecure"] == "1"
            if let alpn = q["alpn"] { node["alpn"] = alpn.components(separatedBy: ",") }
            if let fp = q["fp"] { node["client-fingerprint"] = fp }
            if q["security"] == "reality" {
                guard let pbk = q["pbk"], !pbk.isEmpty else { throw malformed }
                node["reality-opts"] = ["public-key": pbk, "short-id": q["sid"] ?? ""]
                node["client-fingerprint"] = q["fp"] ?? "chrome"
            }
        }
        if ["vless", "trojan"].contains(scheme) {
            let transport = q["type"] ?? "tcp"
            guard ["tcp", "ws", "grpc"].contains(transport) else { throw ChengluError.message("该传输暂不支持链接导入，请使用 Clash 配置。") }
            if transport == "ws" { node["network"] = "ws"; node["ws-opts"] = ["path": q["path"] ?? "/", "headers": ["Host": q["host"] ?? host]] }
            if transport == "grpc" { node["network"] = "grpc"; node["grpc-opts"] = ["grpc-service-name": q["serviceName"] ?? ""] }
        }
        return node
    }
}
