import Foundation

enum ProxyPlan {
    // 只写必要键，保留与本应用无关的网络设置。
    static let keys = ["HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy", "HTTPSPort", "SOCKSEnable", "SOCKSProxy", "SOCKSPort", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable", "ExceptionsList", "ExcludeSimpleHostnames"]
    static func enabled(original: [String: Any], port: Int) -> [String: Any] {
        var config = original
        for prefix in ["HTTP", "HTTPS", "SOCKS"] {
            config[prefix + "Enable"] = 1; config[prefix + "Proxy"] = "127.0.0.1"; config[prefix + "Port"] = port
        }
        config["ProxyAutoConfigEnable"] = 0; config["ProxyAutoDiscoveryEnable"] = 0
        config["ExceptionsList"] = ["localhost", "127.0.0.1", "*.local", "169.254/16"]
        config["ExcludeSimpleHostnames"] = 1
        return config
    }
    static func isOwned(_ config: [String: Any], port: Int) -> Bool {
        ["HTTP", "HTTPS", "SOCKS"].contains {
            config[$0 + "Proxy"] as? String == "127.0.0.1" && (config[$0 + "Port"] as? NSNumber)?.intValue == port
                && (config[$0 + "Enable"] as? NSNumber)?.intValue == 1
        }
    }
    static func isFullyApplied(_ config: [String: Any], port: Int) -> Bool {
        ["HTTP", "HTTPS", "SOCKS"].allSatisfy {
            config[$0 + "Proxy"] as? String == "127.0.0.1" && (config[$0 + "Port"] as? NSNumber)?.intValue == port
                && (config[$0 + "Enable"] as? NSNumber)?.intValue == 1
        } && (config["ProxyAutoConfigEnable"] as? NSNumber)?.intValue != 1
          && (config["ProxyAutoDiscoveryEnable"] as? NSNumber)?.intValue != 1
    }
    static func restore(original: [String: Any], applied: [String: Any], current: [String: Any]) -> [String: Any] {
        var restored = current
        // 后来由其他工具修改的整组代理/自动配置不覆盖，避免重新打开部分旧配置。
        let groups = [["HTTPEnable", "HTTPProxy", "HTTPPort"], ["HTTPSEnable", "HTTPSProxy", "HTTPSPort"], ["SOCKSEnable", "SOCKSProxy", "SOCKSPort"], ["ProxyAutoConfigEnable", "ProxyAutoConfigURLString"], ["ProxyAutoDiscoveryEnable"], ["ExceptionsList", "ExcludeSimpleHostnames"]]
        for group in groups {
            let unchanged = group.allSatisfy { key in
                let a = applied[key] as? NSObject, c = current[key] as? NSObject
                return (a == nil && c == nil) || (a != nil && c != nil && a!.isEqual(c!))
            }
            if unchanged { for key in group { restored[key] = original[key] } }
        }
        return restored
    }
}
