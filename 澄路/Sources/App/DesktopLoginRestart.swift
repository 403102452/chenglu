import AppKit

@MainActor enum DesktopLoginRestart {
    private static var file:URL {Paths.root.appendingPathComponent("desktop-login-resume.json")}
    static func restart(accountID:String)throws {
        let context=DesktopLoginResume(accountID:accountID)
        guard context.valid(),let model=AppDelegate.model,!model.guardBusy,!model.phase.isBusy,!model.importBusy,!model.screeningBusy,!model.diagnosticRepairBusy else{throw ChengluError.message("请等当前网络操作完成，再重启澄路。")}
        guard !model.hasActiveSession || model.systemProtectionActive else{throw ChengluError.message("当前连接尚未交给防护后台，不能在保持连接的同时重启。")}
        let executable=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ChengluRelaunch")
        guard FileManager.default.isExecutableFile(atPath:executable.path) else{throw ChengluError.message("应用包缺少重启组件，请重新安装完整客户端。")}
        try PrivateFiles.write(JSONEncoder().encode(context),to:file)
        let process=Process();process.executableURL=executable;process.arguments=[String(getpid())]
        process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
        do{try process.run()}catch{try? FileManager.default.removeItem(at:file);throw error}
        AppDelegate.updateExitAuthorized=true
        NSApp.terminate(nil)
    }
    static func resumeIfNeeded()async {
        guard let data=try? Data(contentsOf:file) else{return}
        // Consume before any suspension: activation refreshes cannot replay it.
        try? FileManager.default.removeItem(at:file)
        guard let context=try? JSONDecoder().decode(DesktopLoginResume.self,from:data),context.valid() else{return}
        do{try await ClaudeDesktopLoginWindow.open(accountID:context.accountID)}
        catch{AppDelegate.model?.errorMessage=error.localizedDescription}
    }
}
