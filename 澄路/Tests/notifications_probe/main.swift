import Foundation
import CryptoKit

if (CommandLine.arguments.count==7 && CommandLine.arguments[1]=="--verify") || (CommandLine.arguments.count==8 && CommandLine.arguments[1]=="--verify-network") {
    let a=CommandLine.arguments,envelope=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:URL(fileURLWithPath:a[2])))
    _ = try BusinessNotificationFeed.verify(envelope,keyPEM:String(contentsOfFile:a[3],encoding:.utf8),deviceID:a[4],nonce:a[5],after:nil,afterNetwork:a.count==8 ? Int(a[7]) : nil,now:Date(timeIntervalSince1970:Double(a[6])!/1000))
    print("Backend notification signature verified");exit(0)
}
var passed=0
func check(_ name:String,_ condition:Bool){guard condition else{fatalError(name)};passed+=1;print("PASS "+name)}
func rejects(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{passed+=1;print("PASS "+name)}}
let key=Curve25519.Signing.PrivateKey(),device=UUID().uuidString,nonce=UUID().uuidString,license=UUID().uuidString,now=Date(timeIntervalSince1970:1806796800),ms=now.timeIntervalSince1970*1000
let prefix=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),pem="-----BEGIN PUBLIC KEY-----\n"+(prefix+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
var payload:[String:Any]=["schema":1,"topic":"device-notifications","mode":"local-sandbox","deviceId":device,"nonce":nonce,"issuedAt":ms,"expiresAt":ms+60000,"latestSequence":10,"nextSequence":10,"reset":false,"items":[],"license":["id":license,"expiresAt":ms+2*86400000,"active":true]]
func envelope(_ object:[String:Any])throws->SignedEnvelope{let data=try JSONSerialization.data(withJSONObject:object);return SignedEnvelope(payload:data.base64EncodedString(),signature:try key.signature(for:data).base64EncodedString(),keyId:"fixture")}
func feed(_ object:[String:Any],after:Int?=nil,afterNetwork:Int?=nil)throws->BusinessNotificationFeed{try BusinessNotificationFeed.verify(envelope(object),keyPEM:pem,deviceID:device,nonce:nonce,after:after,afterNetwork:afterNetwork,now:now)}
let initial=try feed(payload)
check("old feeds retain unknown unread count",initial.unreadCount==nil)
var counted=payload;counted["unreadCount"]=3
check("signed unread count is available",try feed(counted).unreadCount==3)
for badCount in [-1,1.5] {var invalid=payload;invalid["unreadCount"]=badCount;rejects("reject malformed unread count"){_ = try feed(invalid)}}
var state=NotificationDeliveryState(deviceID:device)
let first=state.plan(initial,now:now)
check("first feed suppresses historical replies but warns of imminent expiry",first.count==1 && first[0].section=="devices")
state.commit(initial,intents:first)
check("repeated expiry stage is deduplicated",state.plan(initial,now:now).isEmpty)
let restarted=try JSONDecoder().decode(NotificationDeliveryState.self,from:JSONEncoder().encode(state))
check("delivery cursor and expiry stage survive restart",restarted.cursor==10 && restarted.plan(initial,now:now).isEmpty)
var later=payload;later["latestSequence"]=12;later["nextSequence"]=12;later["items"]=[["id":UUID().uuidString,"sequence":11,"kind":"ticket_reply"],["id":UUID().uuidString,"sequence":12,"kind":"ticket_reply"]]
let newFeed=try feed(later,after:10),intents=state.plan(newFeed,now:now)
check("multiple replies aggregate into one private notification",intents.count==1 && intents[0].body.contains("2 条") && intents[0].section=="tickets")
check("failed dispatch leaves cursor available for retry",state.cursor==10 && state.plan(newFeed,now:now)==intents)
state.commit(newFeed,intents:intents)
check("successful dispatch does not repeat an identical response",state.plan(newFeed,now:now).isEmpty)
check("different bound device cannot receive old notifications",!state.valid(for:UUID().uuidString) && NotificationDeliveryState(deviceID:UUID().uuidString).plan(newFeed,now:now).isEmpty)
let dayReminder=state.plan(initial,now:now.addingTimeInterval(86401));state.commit(initial,intents:dayReminder)
check("24-hour expiry threshold has its own single reminder",dayReminder.count==1 && dayReminder[0].body.contains("24小时") && state.plan(initial,now:now.addingTimeInterval(86401)).isEmpty)
let expired=state.plan(initial,now:now.addingTimeInterval(2*86400));state.commit(initial,intents:expired)
check("expiry notification is separate and deduplicated",expired.count==1 && expired[0].body.contains("已到期") && state.plan(initial,now:now.addingTimeInterval(2*86400)).isEmpty)
for (field,value) in [("deviceId",UUID().uuidString),("nonce",UUID().uuidString),("topic","config")] {var invalid=payload;invalid[field]=value;rejects("reject mismatched "+field){_ = try feed(invalid)}}
var stale=payload;stale["issuedAt"]=ms-70000;stale["expiresAt"]=ms-10000
rejects("reject expired signed feed"){_ = try feed(stale)}
let signed=try envelope(payload),bad=SignedEnvelope(payload:signed.payload,signature:Data(repeating:0,count:64).base64EncodedString(),keyId:signed.keyId)
rejects("reject tampered signature"){_ = try BusinessNotificationFeed.verify(bad,keyPEM:pem,deviceID:device,nonce:nonce,after:nil,now:now)}
var wrongOrder=later;wrongOrder["items"]=[["id":UUID().uuidString,"sequence":12,"kind":"ticket_reply"],["id":UUID().uuidString,"sequence":11,"kind":"ticket_reply"]]
rejects("reject reversed event sequence"){_ = try feed(wrongOrder,after:10)}
var gap=later;gap["nextSequence"]=13;gap["latestSequence"]=13
rejects("reject cursor advancing past returned events"){_ = try feed(gap,after:10)}
var invalidLicense=payload;invalidLicense["license"]=["id":license,"active":true,"expiresAt":1e30]
rejects("reject out-of-range expiry without integer trap"){_ = try feed(invalidLicense)}
var permanent=payload;permanent["license"]=["id":license,"active":true,"expiresAt":NSNull()]
check("permanent entitlement has no expiry reminder",NotificationDeliveryState(deviceID:device).plan(try feed(permanent),now:now).isEmpty)
var reset=payload;reset["reset"]=true
let resetFeed=try feed(reset,after:100)
check("server restored cursor can safely establish a new baseline",resetFeed.reset && resetFeed.items.isEmpty && resetFeed.nextSequence==10)
check("unchanged protection phase and startup baseline produce no notification",ProtectionNoticePolicy.title(previous:nil,phase:"protected",mode:"protected")==nil && ProtectionNoticePolicy.title(previous:"protected:protected",phase:"protected",mode:"protected")==nil)
check("background failure and unavailable IPC produce explicit fixed notices",ProtectionNoticePolicy.title(previous:"protected:protected",phase:"blocked",mode:"protected")=="防护后台报告阻断状态" && ProtectionNoticePolicy.title(previous:"blocked:protected",phase:"unknown",mode:"unknown")=="防护状态暂无法确认")
check("pause mode changes are distinguished without including raw details",ProtectionNoticePolicy.title(previous:"paused:selective-pause",phase:"paused",mode:"wifi-login")=="防护进入认证暂停" && !ProtectionNoticePolicy.titles.contains("private-ticket-text"))
var quotaPayload=permanent
quotaPayload["network"]=["latestSequence":2,"nextSequence":2,"reset":false,"items":[["id":UUID().uuidString,"sequence":1,"kind":"network_quota"],["id":UUID().uuidString,"sequence":2,"kind":"network_quota"]]]
let quotaFeed=try feed(quotaPayload,afterNetwork:0)
var quotaState=NotificationDeliveryState(deviceID:device)
let quotaIntents=quotaState.plan(quotaFeed,now:now)
check("quota notification uses fixed private text and native network destination",quotaIntents.count==1 && quotaIntents[0].section=="network" && quotaIntents[0].body.contains("套餐额度"))
check("quota dispatch failure preserves both cursors for retry",quotaState.cursor==nil && quotaState.networkCursor==nil && quotaState.plan(quotaFeed,now:now)==quotaIntents)
quotaState.commit(quotaFeed,intents:quotaIntents)
let quotaRestart=try JSONDecoder().decode(NotificationDeliveryState.self,from:JSONEncoder().encode(quotaState))
check("quota cursor survives restart independently of tickets",quotaRestart.networkCursor==2 && quotaRestart.cursor==10 && quotaRestart.plan(quotaFeed,now:now).isEmpty)
let legacyState=try JSONDecoder().decode(NotificationDeliveryState.self,from:JSONSerialization.data(withJSONObject:["deviceID":device,"cursor":10,"expiryKeys":[]]))
check("legacy delivery state has an independent empty network cursor",legacyState.networkCursor==nil && legacyState.cursor==10)
rejects("quota historical events forbidden during first baseline"){_ = try feed(quotaPayload)}
for event in [["id":UUID().uuidString,"sequence":1,"kind":"ticket_reply"] as [String:Any],["id":"bad","sequence":1,"kind":"network_quota"],["id":UUID().uuidString,"sequence":0,"kind":"network_quota"]] {
 var invalid=permanent;invalid["network"]=["latestSequence":1,"nextSequence":1,"reset":false,"items":[event]]
 rejects("invalid quota event rejected"){_ = try feed(invalid,afterNetwork:0)}
}
var quotaReset=permanent;quotaReset["network"]=["latestSequence":1,"nextSequence":1,"reset":true,"items":[]]
let qreset=try feed(quotaReset,afterNetwork:2);quotaState.commit(qreset,intents:[])
check("network restore resets only its own cursor",quotaState.networkCursor==1 && quotaState.cursor==10)
check("notification navigation permits native network and rejects arbitrary routes",BusinessNotificationDestination.section("network")=="network" && BusinessNotificationDestination.section("https://evil.invalid")==nil)
print("\(passed) notification policy checks passed")
