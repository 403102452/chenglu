import Foundation
import CryptoKit

@main struct Tests {
 @MainActor static func main()async throws {
  if CommandLine.arguments.count==2 {
   let v=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as! [String:Any]
   let e=try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:v["envelope"]!))
   let f=try NetworkStatusFeed.verify(e,keyPEM:v["key"] as! String,deviceID:v["device"] as! String,nonce:v["nonce"] as! String,expectedMode:v["mode"] as! String,now:Date(timeIntervalSince1970:(v["now"] as! Double)/1000))
   precondition(f.items.count==1);print("PASS actual upstream signed network feed accepted by Swift");return
  }
  var count=0
  func check(_ name:String,_ value:Bool){precondition(value,name);count+=1;print("PASS "+name)}
  let key=Curve25519.Signing.PrivateKey(),device=UUID().uuidString.lowercased(),license=UUID().uuidString.lowercased(),nonce=UUID().uuidString.lowercased(),id=UUID().uuidString.lowercased(),now=Date(),ms=now.timeIntervalSince1970*1000
  let der=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation
  let pem="-----BEGIN PUBLIC KEY-----\n"+der.base64EncodedString()+"\n-----END PUBLIC KEY-----"
  let policy:[String:Any]=["monthlyBytes":NSNull(),"rateMbps":20,"connections":3,"overage":"suspend","existingConnections":"disconnect","graceSeconds":NSNull(),"video":"unspecified","downloads":"allowed"]
  var item:[String:Any]=["id":id,"name":"隔离测试出口","expectedIPv4":"8.8.4.4","testOnly":true,"entitlement":"active","state":"active","policy":policy,"authority":"local-owner-unix-socket","checkedAt":ms,"leaseExpiresAt":ms+90000,"usage":["period":"2026-12","uploadBytes":123,"downloadBytes":456],"connections":1,"enabled":true]
  var payload:[String:Any]=["schema":1,"topic":"device-network","mode":"website-managed","deviceId":device,"licenseId":license,"nonce":nonce,"issuedAt":ms,"expiresAt":ms+30000,"items":[item]]
  func signed(_ value:[String:Any])throws->Data {
   let data=try JSONSerialization.data(withJSONObject:value),signature=try key.signature(for:data)
   return try JSONSerialization.data(withJSONObject:["payload":data.base64EncodedString(),"signature":signature.base64EncodedString(),"keyId":"test"])
  }
  func verify(_ value:[String:Any])throws->NetworkStatusFeed {try NetworkStatusFeed.verify(JSONDecoder().decode(SignedEnvelope.self,from:signed(value)),keyPEM:pem,deviceID:device,nonce:nonce,expectedMode:"website-managed",now:now)}
  let f=try verify(payload)
  let observation:[String:Any]=["state":"http-denied","httpStatus":403,"measuredAt":ms]
  let diag:[String:Any]=["clientEntry":["state":"observed","measuredAt":ms],"entryExit":["state":"same-host","measuredAt":ms],"exitTarget":observation]
  var diagnosticItem=item;diagnosticItem["diagnostics"]=diag;var diagnosticPayload=payload;diagnosticPayload["items"]=[diagnosticItem]
  let diagnosticFeed=try verify(diagnosticPayload),target=diagnosticFeed.items[0].diagnostics!.exitTarget
  check("403 diagnostic never changes active entitlement",diagnosticFeed.items[0].title(now:now,feedExpiresAt:diagnosticFeed.expiresAt)=="入口接入已确认")
  check("target denial is not all-network outage",target.title(now:now,available:true).contains("不等于全网断线"))
  check("probe expires independently at 90 seconds",target.title(now:now.addingTimeInterval(90),available:true).hasPrefix("未知"))
  check("stale authority hides even fresh target evidence",target.title(now:now,available:false).hasPrefix("未知"))
  for mutation in [["measuredAt":ms+1] as [String:Any],["httpStatus":200],["state":"network-down"],["state":"unknown"],["state":"tls-failed"]] {
   var changed=observation;for(k,v) in mutation{changed[k]=v};var d=diag;d["exitTarget"]=changed;var i=diagnosticItem;i["diagnostics"]=d;var p=payload;p["items"]=[i]
   var rejected=false;do{_ = try verify(p)}catch{rejected=true};check("invalid diagnostic rejected "+String(describing:mutation),rejected)
  }
  for state in ["upstream-connected","upstream-connect-failed","upstream-tls-failed","upstream-denied","upstream-timeout"] {
   var d=diag;d["entryExit"]=["state":state,"measuredAt":ms];d["exitTarget"]=["state":"upstream-unavailable","measuredAt":ms]
   var i=item;i["diagnostics"]=d;var p=payload;p["items"]=[i];let result=try verify(p),observation=result.items[0].diagnostics!.entryExit
   check("signed fixed upstream observation "+state,!observation.title(now:now,available:true).hasPrefix("未知"))
   check("fixed upstream state expires "+state,observation.title(now:now.addingTimeInterval(90),available:true).hasPrefix("未知"))
   check("upstream failure never claims target failure "+state,result.items[0].diagnostics!.exitTarget.title(now:now,available:true).contains("尚未完成"))
  }
  check("signed identity and measured usage",f.items[0].usage?.uploadBytes==123 && f.items[0].fresh(now:now,feedExpiresAt:f.expiresAt))
  check("meter expires after 15 seconds",!f.items[0].fresh(now:now.addingTimeInterval(15),feedExpiresAt:f.expiresAt))
  var quotaPolicy=policy;quotaPolicy["monthlyBytes"]=100;quotaPolicy["overage"]="notify"
  var quotaItem=item;quotaItem["policy"]=quotaPolicy;var quotaPayload=payload;quotaPayload["items"]=[quotaItem]
  let quotaFeed=try verify(quotaPayload)
  check("soft quota explicitly keeps access and reports allowance",quotaFeed.items[0].quotaMessage(now:now,feedExpiresAt:quotaFeed.expiresAt)?.contains("继续接入")==true && quotaFeed.items[0].title(now:now,feedExpiresAt:quotaFeed.expiresAt)=="入口接入已确认")
  check("expired authority cannot claim current quota exhaustion",quotaFeed.items[0].quotaMessage(now:now.addingTimeInterval(15),feedExpiresAt:quotaFeed.expiresAt)==nil)
  check("envelope expires independently",!f.items[0].fresh(now:now,feedExpiresAt:ms))
  check("active receipt reports only ingress",f.items[0].title(now:now,feedExpiresAt:f.expiresAt)=="入口接入已确认")
  var remotePayload=payload;var remoteItem=item;remoteItem["authority"]="pinned-mutual-tls";remotePayload["items"]=[remoteItem]
  let remoteFeed=try verify(remotePayload)
  check("signed remote meter shares strict freshness rules",remoteFeed.items[0].fresh(now:now,feedExpiresAt:remoteFeed.expiresAt) && !remoteFeed.items[0].fresh(now:now.addingTimeInterval(15),feedExpiresAt:remoteFeed.expiresAt))
  var cases:[(String,[String:Any])]=[]
  for (field,value) in [("deviceId",UUID().uuidString),("nonce",UUID().uuidString),("mode","local-sandbox"),("topic","config"),("licenseId","invalid")] {var p=payload;p[field]=value;cases.append((field,p))}
  for (field,value) in [("issuedAt",ms+6000),("issuedAt",ms-31000),("expiresAt",ms),("expiresAt",ms+31000)] {var p=payload;p[field]=value;cases.append((field+String(value),p))}
  for (field,value) in [("name","bad\nlabel" as Any),("id","bad"),("connections",-1),("checkedAt",NSNull()),("authority","client-reported"),("leaseExpiresAt",ms+110000),("expectedIPv4","::1"),("usage",["period":"2026-13","uploadBytes":1,"downloadBytes":2]),("usage",["period":"2026-12","uploadBytes":-1,"downloadBytes":2]),("policy",["overage":"unknown"])] {
   var i=item;i[field]=value;var p=payload;p["items"]=[i];cases.append((field+String(describing:value),p))
  }
  var repeated=payload;repeated["items"]=[item,item];cases.append(("duplicate records",repeated))
  for (name,p) in cases {var rejected=false;do{_ = try verify(p)}catch{rejected=true};check("reject "+name,rejected)}
  var tamper=try JSONSerialization.jsonObject(with:signed(payload)) as! [String:Any];tamper["signature"]=Data(repeating:0,count:64).base64EncodedString()
  do{_ = try NetworkStatusFeed.verify(JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:tamper)),keyPEM:pem,deviceID:device,nonce:nonce,expectedMode:"website-managed",now:now);preconditionFailure("tampered accepted")}catch{check("tampered signature rejected",true)}
  for (entitlement,enabled,connections,title) in [("revoked",true,1,"权益已停止，入口停用待确认"),("revoked",false,1,"已拒绝新连接 · 等待已有连接结束"),("revoked",false,0,"服务端已确认停止"),("expired",true,1,"网络权益已到期，停用待确认")] {
   item["entitlement"]=entitlement;item["enabled"]=enabled;item["connections"]=connections;item["state"]=enabled ? "revoke-pending" : connections==0 ? "stopped":"draining";payload["items"]=[item]
   let f=try verify(payload);check(title,f.items[0].title(now:now,feedExpiresAt:f.expiresAt)==title)
  }
  for field in ["checkedAt","usage","enabled","connections","leaseExpiresAt"]{item[field]=NSNull()}
  item["entitlement"]="active";item["authority"]="not-connected";item["state"]="not-connected";payload["items"]=[item]
  check("unconnected never reports zero",try verify(payload).items[0].title(now:now,feedExpiresAt:ms+30000)=="服务端计量尚未接入")
  var identity=ManagedNetworkModel.Identity(deviceID:device,keyPEM:pem,mode:"website-managed"),fail=false,hold=false,requests=0
  var continuation:CheckedContinuation<Void,Never>?
  let model=ManagedNetworkModel(dependencies:.init(start:{},identity:{identity},request:{did,body in
   requests+=1;check("request only includes nonce",Set(body.keys)==["nonce"] && did==device)
   check("nonce canonical UUID",(body["nonce"] as? String)==(body["nonce"] as? String)?.lowercased())
   if hold{await withCheckedContinuation{continuation=$0}}
   if fail{throw ChengluError.message("PRIVATE_CREDENTIAL_MUST_NOT_LEAK")}
   var p=payload;p["nonce"]=body["nonce"];return try signed(p)
  },now:{now}))
  await model.refresh();check("model accepts signed data",model.feed != nil && model.issue.isEmpty && !model.loading)
  fail=true;await model.refresh();check("failed refresh clears stale feed without leaking error",model.feed==nil && !model.issue.isEmpty && !model.issue.contains("PRIVATE_CREDENTIAL"));fail=false
  hold=true;let a=Task{await model.refresh()};while continuation==nil{await Task.yield()};let previous=requests
  await model.refresh();check("single flight avoids duplicate requests",requests==previous)
  model.cancel();continuation?.resume();continuation=nil;await a.value
  check("cancel discards late signed result",model.feed==nil && !model.loading && model.issue.isEmpty)
  let b=Task{await model.refresh()};while continuation==nil{await Task.yield()}
  identity = .init(deviceID:UUID().uuidString,keyPEM:pem,mode:"website-managed")
  continuation?.resume();continuation=nil;await b.value
  check("rebind during request discards prior device data",model.feed==nil && !model.issue.isEmpty)
  print("Network status checks: \(count)")
 }
}
