import Foundation
import CryptoKit
if CommandLine.arguments.count>1 {
 let folder=URL(fileURLWithPath:CommandLine.arguments[1])
 let context=try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("context.json"))) as! [String:Any]
 let e=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:folder.appendingPathComponent("receipt.json")))
 let publicKey=try String(contentsOf:folder.appendingPathComponent("key.pem"),encoding:.utf8)
 let date=Date(timeIntervalSince1970:(context["issuedAt"] as! Double)/1000)
 var r=NodeScreeningReport(profileID:UUID(),sourceDigest:context["sourceDigest"] as! String,target:.claude,measuredAt:date,results:[])
 r.id=UUID(uuidString:context["reportId"] as! String)!
 let result=try NodeReputationReceipt.verify(e,keyPEM:publicKey,deviceID:context["deviceId"] as! String,report:r,ip:context["ip"] as! String,now:date)
 precondition(result.verdict==context["verdict"] as! String)
 precondition(result.eligibleForConnection == (result.verdict=="passed"))
 print("PASS website signed free receipt: \(result.verdict)")
 exit(0)
}
let key=Curve25519.Signing.PrivateKey()
let der=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation
let pem="-----BEGIN PUBLIC KEY-----\n"+der.base64EncodedString()+"\n-----END PUBLIC KEY-----"
let now=Date(),stamp=now.timeIntervalSince1970*1000,device=UUID().uuidString
let report=NodeScreeningReport(profileID:UUID(),sourceDigest:String(repeating:"a",count:64),target:.claude,measuredAt:now,results:[])
var value:[String:Any]=["schema":1,"topic":"claude-screening","id":"free-fixture","deviceId":device,"reportId":report.id.uuidString,"sourceDigest":report.sourceDigest,"ip":"8.8.8.8","verdict":"passed","reason":"free fixture","evidenceMode":"live","issuedAt":stamp,"expiresAt":stamp+60000,"provider":"Origin ASN + IPsum","policyVersion":"public-feeds-v1","evidenceType":"public-feed-screening","dataUpdatedAt":stamp-1000,"dataExpiresAt":stamp+60000,"listHits":0,"asn":15169]
func check(_ v:[String:Any])throws->NodeReputationReceipt{
 let payload=try JSONSerialization.data(withJSONObject:v)
 let envelope=SignedEnvelope(payload:payload.base64EncodedString(),signature:try key.signature(for:payload).base64EncodedString(),keyId:"fixture")
 return try NodeReputationReceipt.verify(envelope,keyPEM:pem,deviceID:device,report:report,ip:"8.8.8.8",now:now)
}
let receipt=try check(value)
precondition(receipt.eligibleForConnection && receipt.country==nil && receipt.timezone==nil)
for (field,bad) in [("policyVersion","bad" as Any),("dataExpiresAt",stamp+100),("listHits",1),("asn",0),("dataUpdatedAt",stamp+1)]{
 var changed=value;changed[field]=bad
 do{_ = try check(changed);fatalError("accepted invalid \(field)")}catch{print("PASS rejects invalid \(field)")}
}
value["evidenceMode"]="fixture";let fixture=try check(value);precondition(!fixture.eligibleForConnection)
value["verdict"]="unknown";let unknown=try check(value);precondition(!unknown.eligibleForConnection)
print("PASS free signed receipt accepted; fixture and unknown never admit connection")
