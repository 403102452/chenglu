import Foundation

/// Opening the installed app preserves its session; it is not proof that the
/// selected account is authenticated there. Never request mail or copy cookies.
@MainActor enum ClaudeDesktopEntry {
    static func open(accountID:String,uid:UInt32,status:()async throws->GuardStatus,
                     accounts:()async throws->[ClaudeDeviceAccount],
                     launch:()async throws->Bool)async throws->Bool {
        let before=try await status()
        guard ClaudeAccessPolicy.permits(before,uid:uid) else{throw ChengluError.message("请先恢复完整防护，再打开 Claude。")}
        let current=try await accounts()
        guard current.contains(where:{$0.id==accountID && $0.available}) else{throw ChengluError.message("此账号已失效或不再分配给本机，请刷新我的账号。")}
        let after=try await status()
        try Task.checkCancellation()
        guard ClaudeAccessPolicy.permits(after,uid:uid),after.generation==before.generation else{throw ChengluError.message("防护会话已变化，请恢复后重试。")}
        return try await launch()
    }
}
