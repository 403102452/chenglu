import Foundation

@MainActor
extension AppModel {
    var timezoneConnectionKey:String {
        "\(generation.uuidString):\(guardStatus.generation ?? ""):\(selectedProfile?.id.uuidString ?? ""):\(selectedNode)"
    }
    func synchronizeExitTimezone(force:Bool=false)async {
        guard phase.isConnected,!timezoneSyncBusy,!guardBusy else{return}
        let session=timezoneConnectionKey
        guard force || timezoneSessionKey != session else{return}
        timezoneSessionKey=session;timezoneSyncBusy=true
        defer{timezoneSyncBusy=false}
        timezoneSyncDetail="正在查询并同步出口时区…"
        do {
            // Both requests are explicitly proxied; there is no direct fallback.
            let args=["--silent","--show-error","--fail","--max-time","12","--max-filesize","65536","--noproxy","","--proxy","http://127.0.0.1:\(preferences.mixedPort)"]
            let trace=try await Runner.run("/usr/bin/curl",args+["https://api.ipify.org"],timeout:15)
            let ip=trace.output.trimmingCharacters(in:.whitespacesAndNewlines)
            guard trace.status==0,IPv4.isAddress(ip) else{throw ChengluError.message("无法确认当前代理出口，请重试同步。")}
            let lookup=try await Runner.run("/usr/bin/curl",args+["https://ipwho.is/?fields=success,ip,timezone.id"],timeout:15)
            guard lookup.status==0 else{throw ChengluError.message("出口时区查询失败，请重试同步。")}
            let zone=try ExitTimezone.parseLookup(Data(lookup.output.utf8),expectedIP:ip)
            guard phase.isConnected,session==timezoneConnectionKey else{return}
            detectedExitTimezone=zone;detectedTimezoneSession=session
            if TimeZone.autoupdatingCurrent.identifier != zone {
                try await ProtectionBridge.ensureInstalled()
                guard phase.isConnected,session==timezoneConnectionKey else{return}
                try await ProtectionBridge.control("timezone",extra:["zone":zone])
            }
            guard phase.isConnected,session==timezoneConnectionKey else{return}
            timezoneSyncDetail="已同步为"+ExitTimezone.displayName(zone)+"；可手动修改或恢复。"
        }catch{timezoneSyncDetail="同步未完成："+error.localizedDescription}
    }
    func setManualTimezone(_ zone:String)async {
        guard !timezoneSyncBusy,!guardBusy else{return}
        errorMessage=nil
        await guardAction("timezone",extra:["zone":zone])
        if errorMessage==nil{timezoneSessionKey=timezoneConnectionKey;timezoneSyncDetail="已手动设置时区；下次连接再自动同步。"}
    }
    func restoreManualTimezone()async {
        guard !timezoneSyncBusy,!guardBusy else{return}
        errorMessage=nil
        await guardAction("timezone-restore")
        if errorMessage==nil{timezoneSessionKey=timezoneConnectionKey;timezoneSyncDetail="已恢复更改前的时区；下次连接再自动同步。"}
    }
}
