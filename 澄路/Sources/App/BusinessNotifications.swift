import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class BusinessNotifications:ObservableObject {
    static let shared=BusinessNotifications()
    @Published var detail="开启通知后，将检查工单回复、流量额度与授权到期。"
    @Published private var inbox:(count:Int,deviceID:String,expiresAt:Date)?
    var unreadMessages:Int? {
        guard let inbox,inbox.expiresAt>Date(),BusinessRuntime.shared.ready,
              (try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8))==inbox.deviceID else{return nil}
        return inbox.count
    }
    private weak var model:AppModel?
    private var polling:Task<Void,Never>?
    private var busy=false
    private var generation=UUID()
    private var baselineOnNextPoll=false
    private let center=UNUserNotificationCenter.current()
    private var stateFile:URL {Paths.root.appendingPathComponent("notification-delivery.json")}

    func start(model:AppModel) {
        self.model=model
        guard polling==nil,Bundle.main.object(forInfoDictionaryKey:"ChengluRecovery") as? Bool != true else{return}
        polling=Task { [weak self] in
            while !Task.isCancelled {guard let self else{return};await self.check();try? await Task.sleep(nanoseconds:30_000_000_000)}
        }
    }
    func preferenceChanged(enabled:Bool)async {
        generation=UUID();baselineOnNextPoll=true
        if !enabled {
            center.removeAllPendingNotificationRequests();center.removeAllDeliveredNotifications()
            detail="通知已关闭；消息仍可在业务中心查看。"
        }else{await check()}
    }
    func check()async {
        guard !busy,let model,!UpdateLaunch.needsStartupHold() else{return}
        busy=true;defer{busy=false};let version=generation
        guard let rawID=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8),let deviceID=UUID(uuidString:rawID) else{inbox=nil;detail="绑定本机设备后可同步消息；系统通知由通知开关单独控制。";return}
        do {
            let runtime=BusinessRuntime.shared;await runtime.refresh()
            guard runtime.ready else{inbox=nil;detail="业务后台未连接，消息未读数与工单提醒暂不可用。";return}
            var state=(try? Data(contentsOf:stateFile)).flatMap{try? JSONDecoder().decode(NotificationDeliveryState.self,from:$0)} ?? NotificationDeliveryState(deviceID:rawID)
            if !state.valid(for:rawID){state=NotificationDeliveryState(deviceID:rawID)}
            if baselineOnNextPoll{state.cursor=nil;state.networkCursor=nil}
            let token=try KeychainStore.get(deviceID,allowInteraction:false),nonce=UUID().uuidString
            var body:[String:Any]=["nonce":nonce];if let cursor=state.cursor{body["after"]=cursor}
            if let cursor=state.networkCursor{body["afterNetwork"]=cursor}
            let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:await runtime.request("/device/notifications",token:token,body:body))
            let feed=try BusinessNotificationFeed.verify(envelope,keyPEM:runtime.publicKey(),deviceID:rawID,nonce:nonce,after:state.cursor,afterNetwork:state.networkCursor)
            guard generation==version,(try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8))==rawID else{inbox=nil;return}
            inbox=feed.unreadCount.map{($0,rawID,Date(timeIntervalSince1970:feed.expiresAt/1000))}
            guard model.preferences.notifications else{detail="通知已关闭；菜单栏未读数每30秒同步，不弹出系统提醒。";return}
            let settings=await center.notificationSettings()
            guard generation==version,model.preferences.notifications,(try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8))==rawID else{return}
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else{detail="系统未允许通知；菜单栏未读数仍每30秒同步。";return}
            let intents=state.plan(feed)
            for intent in intents {
                guard generation==version,model.preferences.notifications else{return}
                let content=UNMutableNotificationContent();content.title=feed.mode=="local-sandbox" ? "澄路 · 本机测试" : "澄路";content.body=intent.body;content.sound = .default;content.userInfo=["section":intent.section]
                try await center.add(UNNotificationRequest(identifier:intent.id,content:content,trigger:nil))
                if generation != version || !model.preferences.notifications || (try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)) != rawID {
                    center.removePendingNotificationRequests(withIdentifiers:[intent.id]);center.removeDeliveredNotifications(withIdentifiers:[intent.id]);return
                }
            }
            guard generation==version,model.preferences.notifications else{return}
            state.commit(feed,intents:intents);try PrivateFiles.write(JSONEncoder().encode(state),to:stateFile);baselineOnNextPoll=false
            detail="工单、流量额度与到期提醒已同步，每30秒检查；首次开启不弹出历史工单或流量提醒。"
        }catch{inbox=nil;detail="消息同步未完成，稍后会重试；可在业务中心查看消息与授权。"}
    }
}

struct BusinessNotificationSettings:View {
    @ObservedObject private var notifications=BusinessNotifications.shared
    var body:some View {Text(notifications.detail).font(.system(size:12)).foregroundStyle(.secondary)}
}
