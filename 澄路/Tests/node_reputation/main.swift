import Foundation

let folder=URL(fileURLWithPath:CommandLine.arguments[1])
let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:folder.appendingPathComponent("receipt.json")))
let key=try String(contentsOf:folder.appendingPathComponent("key.pem"),encoding:.utf8)
let c=try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent("context.json"))) as! [String:Any]
let now=Date(timeIntervalSince1970:(c["now"] as! Double)/1000),device=c["deviceId"] as! String,ip=c["ip"] as! String
var report=NodeScreeningReport(profileID:UUID(),sourceDigest:c["sourceDigest"] as! String,target:.claude,measuredAt:now,results:[])
report.id=UUID(uuidString:c["reportId"] as! String)!
var count=0
func check(_ name:String,_ ok:Bool){guard ok else{fatalError(name)};count+=1;print("PASS "+name)}
func reject(_ name:String,_ f:()throws->Void){do{try f();fatalError(name)}catch{count+=1;print("PASS "+name)}}
func receipt(_ e:SignedEnvelope?=nil,_ d:String?=nil,_ r:NodeScreeningReport?=nil,_ address:String?=nil,_ date:Date?=nil)throws->NodeReputationReceipt {
 try NodeReputationReceipt.verify(e ?? envelope,keyPEM:key,deviceID:d ?? device,report:r ?? report,ip:address ?? ip,now:date ?? now)
}
let value=try receipt()
check("Node signed receipt verifies in Swift",value.verdict=="passed")
check("UUID case does not reject signed reputation",try receipt(nil,device.uppercased()).verdict==value.verdict)
var chatReport=NodeScreeningReport(profileID:report.profileID,sourceDigest:report.sourceDigest,target:.chatgpt,measuredAt:now,results:[]);chatReport.id=report.id
check("IP reputation is independent of target-site challenge",try receipt(nil,nil,chatReport).verdict==value.verdict)
check("simulated reputation never authorizes a real connection",!value.eligibleForConnection)
reject("signature tampering is rejected"){_ = try receipt(SignedEnvelope(payload:Data("{}".utf8).base64EncodedString(),signature:envelope.signature,keyId:envelope.keyId))}
reject("other device cannot reuse receipt"){_ = try receipt(nil,UUID().uuidString)}
reject("other IP cannot reuse receipt"){_ = try receipt(nil,nil,nil,"1.1.1.1")}
var other=report;other.id=UUID()
reject("other scan cannot reuse receipt"){_ = try receipt(nil,nil,other)}
var changed=NodeScreeningReport(profileID:report.profileID,sourceDigest:String(repeating:"0",count:64),target:.claude,measuredAt:now,results:[])
changed.id=report.id
reject("changed source invalidates receipt"){_ = try receipt(nil,nil,changed)}
reject("expired reputation cannot authorize a connection"){_ = try receipt(nil,nil,nil,nil,now.addingTimeInterval(86401))}
reject("clock rollback cannot resurrect future receipt"){_ = try receipt(nil,nil,nil,nil,now.addingTimeInterval(-60))}
var options=GuardOptions();options.reputationExpiresAt=Date().addingTimeInterval(-1)
reject("root start rejects expired reputation"){try options.validate()}
options.reputationExpiresAt=Date().addingTimeInterval(90000)
reject("root start rejects excessively long reputation validity"){try options.validate()}
let old=GuardOptions();let decoded=try JSONDecoder().decode(GuardOptions.self,from:JSONEncoder().encode(old));check("legacy options remain decodable",decoded.reputationExpiresAt==nil)
print("\(count) reputation receipt checks passed")
