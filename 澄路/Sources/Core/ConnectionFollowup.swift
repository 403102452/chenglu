import Foundation

/// Optional connection work shares the original administrator invocation, and
/// is pinned to the successfully established session. Failures are reported,
/// never silently retried with another authorization prompt.
enum ConnectionFollowup {
    static func run(uid:UInt32,deepCheck:Bool,request:([String:Any])throws->[String:Any],lookup:(Int,String)throws->String)->[String:Any] {
        var result:[String:Any]=["deepCheckStarted":false]
        do {
            let status=try request(["action":"status"])
            guard status["phase"] as? String=="protected",(status["owner"] as? NSNumber)?.uint32Value==uid,
                  let generation=status["generation"] as? String,!generation.isEmpty,
                  let port=(status["mixedPort"] as? NSNumber)?.intValue,(1024...65535).contains(port),
                  let ip=status["exitIPv4"] as? String,IPv4.isAddress(ip) else {
                throw ChengluError.message("连接尚未确认，自动时区与深度检查未执行。")
            }
            do {
                let zone=try lookup(port,ip)
                _ = try request(["action":"timezone","uid":uid,"zone":zone,"expectedGeneration":generation])
                result["timezone"]=zone
            }catch{result["timezoneIssue"]="出口时区同步未完成，请在时间设置中重试。"}
            if deepCheck {
                do {
                    _ = try request(["action":"deep-check","uid":uid,"expectedGeneration":generation])
                    result["deepCheckStarted"]=true
                }catch{result["deepCheckIssue"]="深度检查未启动，请查看当前防护状态后重试。"}
            }
        }catch{result["timezoneIssue"]="连接尚未确认，自动时区与深度检查未执行。"}
        return result
    }
    static func runAsync(uid:UInt32,deepCheck:Bool,request:([String:Any])async throws->[String:Any],lookup:(Int,String)async throws->String)async ->[String:Any] {
        var result:[String:Any]=["deepCheckStarted":false]
        do {
            let status=try await request(["action":"status"])
            guard status["phase"] as? String=="protected",(status["owner"] as? NSNumber)?.uint32Value==uid,
                  let generation=status["generation"] as? String,!generation.isEmpty,
                  let port=(status["mixedPort"] as? NSNumber)?.intValue,(1024...65535).contains(port),
                  let ip=status["exitIPv4"] as? String,IPv4.isAddress(ip) else {
                throw ChengluError.message("连接尚未确认，自动时区与深度检查未执行。")
            }
            do {
                let zone=try await lookup(port,ip)
                _ = try await request(["action":"timezone","uid":uid,"zone":zone,"expectedGeneration":generation])
                result["timezone"]=zone
            }catch{result["timezoneIssue"]="出口时区同步未完成，请在时间设置中重试。"}
            if deepCheck {
                do {
                    _ = try await request(["action":"deep-check","uid":uid,"expectedGeneration":generation])
                    result["deepCheckStarted"]=true
                }catch{result["deepCheckIssue"]="深度检查未启动，请查看当前防护状态后重试。"}
            }
        }catch{result["timezoneIssue"]="连接尚未确认，自动时区与深度检查未执行。"}
        return result
    }
}
