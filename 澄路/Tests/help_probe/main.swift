import Foundation
import CryptoKit

if CommandLine.arguments.count==7,CommandLine.arguments[1]=="--verify" {
    let a=CommandLine.arguments,envelope=try JSONDecoder().decode(SignedEnvelope.self,from:Data(contentsOf:URL(fileURLWithPath:a[2])))
    _ = try HelpCatalog.verify(envelope,keyPEM:String(contentsOfFile:a[3],encoding:.utf8),instanceID:a[4],nonce:a[5],now:Date(timeIntervalSince1970:Double(a[6])!/1000))
    print("Verified backend help signature");exit(0)
}
var passed=0
func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};passed+=1;print("PASS "+name)}
func rejects(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{passed+=1;print("PASS "+name)}}
let key=Curve25519.Signing.PrivateKey(),instance=UUID().uuidString,nonce=UUID().uuidString,now=Date(),ms=now.timeIntervalSince1970*1000
let prefix=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),pem="-----BEGIN PUBLIC KEY-----\n"+(prefix+key.publicKey.rawRepresentation).base64EncodedString()+"\n-----END PUBLIC KEY-----"
let item:[String:Any]=["id":UUID().uuidString,"title":"Network recovery","body":"Read this offline. <script>literal</script>","version":2]
let payload:[String:Any]=["schema":1,"topic":"published-help","mode":"local-sandbox","instanceId":instance,"revision":3,"nonce":nonce,"issuedAt":ms,"expiresAt":ms+60000,"items":[item]]
func envelope(_ value:[String:Any])throws->SignedEnvelope{let data=try JSONSerialization.data(withJSONObject:value);return SignedEnvelope(payload:data.base64EncodedString(),signature:try key.signature(for:data).base64EncodedString(),keyId:"test")}
func verify(_ value:[String:Any])throws->HelpCatalog{try HelpCatalog.verify(envelope(value),keyPEM:pem,instanceID:instance,nonce:nonce,now:now)}
let signed=try envelope(payload),catalog=try verify(payload)
check("verified help searches title and body without transforming literal content",catalog.search("NETWORK offline").count==1&&catalog.search("missing").isEmpty&&catalog.items[0].body.contains("<script>"))
let folder=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-help-"+UUID().uuidString)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
defer{try? FileManager.default.removeItem(at:folder)}
let file=folder.appendingPathComponent("cache.json"),cache=HelpCache(envelope:signed,savedAt:now)
try cache.save(file)
check("signed content persists and loads without a running service",try HelpCache.load(file,keyPEM:pem,instanceID:instance)?.1.items.count==1)
check("expired network lease remains readable only as offline cache",try HelpCatalog.verify(signed,keyPEM:pem,instanceID:instance,now:now.addingTimeInterval(86400)).revision==3)
rejects("expired sync response cannot replace cache"){_ = try HelpCatalog.verify(signed,keyPEM:pem,instanceID:instance,nonce:nonce,now:now.addingTimeInterval(120))}
rejects("older publication cannot replace newer catalogue"){_ = try HelpCatalog.verify(signed,keyPEM:pem,instanceID:instance,nonce:nonce,minimumRevision:4)}
rejects("other business instance is rejected"){_ = try HelpCatalog.verify(signed,keyPEM:pem,instanceID:UUID().uuidString)}
rejects("wrong nonce is rejected"){_ = try HelpCatalog.verify(signed,keyPEM:pem,instanceID:instance,nonce:UUID().uuidString)}
let bad=SignedEnvelope(payload:signed.payload,signature:Data(repeating:0,count:64).base64EncodedString(),keyId:"test")
rejects("changed cache cannot pass signature check"){_ = try HelpCatalog.verify(bad,keyPEM:pem,instanceID:instance)}
var duplicate=payload;duplicate["items"]=[item,item]
rejects("duplicate articles are rejected"){_ = try verify(duplicate)}
let link=folder.appendingPathComponent("link.json");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
rejects("cache symlinks are not followed"){_ = try HelpCache.load(link,keyPEM:pem,instanceID:instance)}
var empty=payload;empty["revision"]=4;empty["items"]=[]
try HelpCache(envelope:envelope(empty),savedAt:now).save(file)
check("successful empty publication removes withdrawn articles from disk cache",try HelpCache.load(file,keyPEM:pem,instanceID:instance)?.1.items.isEmpty==true)
print("\(passed) help policy checks passed")
