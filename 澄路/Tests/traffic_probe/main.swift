import Foundation
import CryptoKit

if CommandLine.arguments.count==5,CommandLine.arguments[1]=="--verify" {
    let a=CommandLine.arguments,envelope=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:URL(fileURLWithPath:a[2])))
    let entry=try JSONDecoder().decode(TrafficEntry.self,from:Data(contentsOf:URL(fileURLWithPath:a[3])))
    try UsageReceipt.verify(envelope,entry:entry,keyPEM:String(contentsOfFile:a[4],encoding:.utf8));print("Verified usage receipt");exit(0)
}
var passed=0
func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};passed+=1;print("PASS "+name)}
func rejects(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{passed+=1;print("PASS "+name)}}
let key=Curve25519.Signing.PrivateKey(),prefix=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])
let pem="-----BEGIN PUBLIC KEY-----\n"+(prefix+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
var binding=BusinessBinding(deviceID:UUID().uuidString,deviceToken:String(repeating:"x",count:40),publicKeyPEM:pem,exitID:"fixture",revision:1,licenseID:UUID().uuidString)
let session=UUID().uuidString,nov=ISO8601DateFormatter().date(from:"2026-11-30T23:59:59Z")!,dec=nov.addingTimeInterval(2)
var ledger=TrafficLedger()
_ = try ledger.observe(epoch:"one",upload:10,download:20,owner:501,session:session,binding:binding,now:nov)
check("first sample counts from a new core's zero",ledger.entries[0].upload==10 && ledger.entries[0].download==20)
let folder=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-traffic-"+UUID().uuidString)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);defer{try? FileManager.default.removeItem(at:folder)}
let file=folder.appendingPathComponent("ledger.json");try JSONEncoder().encode(ledger).write(to:file,options:.atomic)
ledger=try JSONDecoder().decode(TrafficLedger.self,from:Data(contentsOf:file))
_ = try ledger.observe(epoch:"one",upload:15,download:30,owner:501,session:session,binding:binding,now:nov)
check("daemon restart retains raw cursor without double counting",ledger.entries[0].upload==15 && ledger.entries[0].download==30)
let before=ledger
var failed=ledger;_ = try failed.observe(epoch:"one",upload:20,download:40,owner:501,session:session,binding:binding,now:nov)
rejects("failed disk commit does not publish the candidate cursor"){try JSONEncoder().encode(failed).write(to:folder.appendingPathComponent("missing/file"),options:.atomic)}
_ = try ledger.observe(epoch:"one",upload:20,download:40,owner:501,session:session,binding:binding,now:nov)
check("retry after failed persistence counts delta exactly once",ledger.entries[0].download==40 && before.entries[0].download==30)
let sent=ledger.entries[0]
_ = try ledger.observe(epoch:"one",upload:25,download:50,owner:501,session:session,binding:binding,now:nov)
try ledger.acknowledge(sent)
check("acknowledging older snapshot leaves later delta pending",ledger.entries[0].pending && ledger.entries[0].acknowledgedDownload==40)
try ledger.acknowledge(ledger.entries[0]);try ledger.acknowledge(sent)
check("replayed acknowledgement cannot regress cursor",!ledger.entries[0].pending && ledger.entries[0].acknowledgedDownload==50)
_ = try ledger.observe(epoch:"one",upload:28,download:60,owner:501,session:session,binding:binding,now:dec)
check("month boundary retains separate UTC sampling dates",ledger.entries.count==2 && ledger.summary(owner:501,now:dec).download==10)
_ = try ledger.observe(epoch:"two",upload:7,download:9,owner:501,session:session,binding:binding,now:dec)
check("new core counter includes first post-restart sample",ledger.entries[1].download==19)
_ = try ledger.observe(epoch:"two",upload:2,download:3,owner:501,session:session,binding:binding,now:dec)
check("counter reset within epoch starts fresh increment",ledger.entries[1].download==22)
let original=binding.licenseID;binding.licenseID=UUID().uuidString
_ = try ledger.observe(epoch:"two",upload:4,download:8,owner:501,session:session,binding:binding,now:dec)
check("license switch preserves original attribution",ledger.entries.count==3 && ledger.entries[1].licenseID==original && ledger.entries[2].download==5)
_ = try ledger.observe(epoch:"three",upload:11,download:12,owner:502,session:UUID().uuidString,binding:nil,now:dec)
check("local use has no business queue and owner totals stay isolated",!ledger.entries.last!.pending && ledger.summary(owner:502,now:dec).download==12 && ledger.summary(owner:501,now:dec).download==27)
binding.licenseID=nil
var journal=GuardJournal();journal.ownerUID=501;journal.business=binding;journal.usageSession=session;journal.enginePID=123;journal.totalUpload=100;journal.totalDownload=200
journal.migrateTraffic()
_ = try journal.trafficLedger!.observe(epoch:"legacy-123",upload:500,download:600,owner:501,session:session,binding:binding,now:nov)
check("legacy migration preserves known usage without inventing missing counter history",journal.trafficLedger!.entries.count==1 && journal.trafficLedger!.entries[0].download==200)
_ = try journal.trafficLedger!.observe(epoch:"legacy-123",upload:510,download:620,owner:501,session:session,binding:binding,now:nov)
check("legacy continuation uses original cumulative session",journal.trafficLedger!.entries[0].download==220 && journal.trafficLedger!.entries[0].day==nil)
var reset=GuardJournal();reset.trafficLedger=journal.trafficLedger
let restored=try JSONDecoder().decode(GuardJournal.self,from:JSONEncoder().encode(reset))
check("stop journal reset can retain pending entries and credentials",restored.trafficLedger!.entries[0].pending && restored.trafficLedger!.entries[0].binding?.deviceID==binding.deviceID)
rejects("negative input cannot advance cursor"){_ = try ledger.observe(epoch:"bad",upload:-1,download:0,owner:501,session:session,binding:nil)}
rejects("oversized input cannot advance cursor"){_ = try ledger.observe(epoch:"bad",upload:TrafficLedger.maximum+1,download:0,owner:501,session:session,binding:nil)}
let unacked=ledger.entries.filter(\.pending).map(\.id);ledger.prune(now:dec.addingTimeInterval(500*86400))
check("retention never deletes unacknowledged records",ledger.entries.filter(\.pending).map(\.id)==unacked)
let entry=ledger.entries.first(where:{$0.day != nil && $0.binding != nil})!
var value:[String:Any]=["schema":1,"topic":"usage-receipt","deviceId":entry.binding!.deviceID,"sessionId":entry.session,"day":entry.day!,"licenseId":entry.licenseID!,"upload":entry.upload,"download":entry.download]
func signed(_ v:[String:Any])throws->SignedEnvelope{let d=try JSONSerialization.data(withJSONObject:v);return SignedEnvelope(payload:d.base64EncodedString(),signature:try key.signature(for:d).base64EncodedString(),keyId:"test")}
try UsageReceipt.verify(signed(value),entry:entry,keyPEM:pem);check("signed receipt matches exact saved packet",true)
value["day"]="2026-12-02";rejects("receipt from another sampling day is rejected"){try UsageReceipt.verify(signed(value),entry:entry,keyPEM:pem)}
value["day"]=entry.day!;value["upload"]=true;rejects("signed malformed boolean counter is rejected"){try UsageReceipt.verify(signed(value),entry:entry,keyPEM:pem)}
print("\(passed) traffic checks passed")
