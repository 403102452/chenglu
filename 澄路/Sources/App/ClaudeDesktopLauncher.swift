import AppKit

@MainActor enum ClaudeDesktopLauncher {
    nonisolated static let bundleID="com.anthropic.claudefordesktop"
    static func open()async throws->Bool {
        guard let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) else{return false}
        guard let bundle=Bundle(url:url),bundle.bundleIdentifier==bundleID,let executable=bundle.executableURL,
              ManagedProcesses.anthropicSigned(executable.path) else{throw ChengluError.message("无法确认已安装的 Claude 官方应用，请检查安装后重试。")}
        try Task.checkCancellation()
        // Open by verified application URL, never by a globally registered URL
        // handler. No email, ticket, sessionKey or auth callback is transferred.
        let configuration=NSWorkspace.OpenConfiguration();configuration.activates=true;configuration.createsNewApplicationInstance=false
        do{_ = try await NSWorkspace.shared.openApplication(at:url,configuration:configuration);return true}
        catch{throw ChengluError.message("未能唤起 Claude 桌面端。请从应用程序中打开 Claude，或选择“网页邮件登录”。")}
    }
}
