import Foundation
import CryptoKit

@main struct ManagementTests {
 @MainActor static func main()async throws {
    if CommandLine.arguments.count==2 {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1]),data=try Data(contentsOf:folder.appendingPathComponent("input.json"))
        let raw=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        let context=try JSONDecoder().decode(ScreeningManagement.self,from:JSONSerialization.data(withJSONObject:raw["context"]!))
        let report=try JSONDecoder().decode(NodeScreeningReport.self,from:JSONSerialization.data(withJSONObject:raw["report"]!))
        do {
            let receipt=try await context.query(ip:"8.8.8.8",report:report,port:raw["port"] as! Int,credential:"scan:11111111-1111-1111-1111-111111111111",folder:folder)
            let verified=try NodeReputationReceipt.verify(receipt,keyPEM:context.publicKeyPEM,deviceID:context.deviceID,report:report,ip:"8.8.8.8")
            print(verified.verdict)
        } catch {print("rejected")}
        return
    }
    var count=0
    func check(_ name:String,_ ok:Bool){precondition(ok,name);count+=1;print("PASS "+name)}
    func rejects(_ name:String,_ f:()throws->Void){do{try f();fatalError(name)}catch{count+=1;print("PASS "+name)}}
    let key=Curve25519.Signing.PrivateKey(),der=Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00])+key.publicKey.rawRepresentation
    let pem="-----BEGIN PUBLIC KEY-----\n"+der.base64EncodedString()+"\n-----END PUBLIC KEY-----",device=UUID().uuidString,token=String(repeating:"a",count:43)
    func context(_ origin:String="https://authority.example",_ t:String?=nil)->ScreeningManagement{ScreeningManagement(origin:origin,publicKeyPEM:pem,deviceID:device,deviceToken:t ?? token)}
    try context().validate()
    for url in ["http://authority.example","https://user:pw@authority.example","https://authority.example:8443","https://authority.example/path","https://authority.example?x=1","https://authority.example#x","https://127.0.0.1","https://[::1]","https://a.local","https://authority.example\nheader=x"]{rejects("reject management origin "+url.debugDescription){try context(url).validate()}}
    rejects("reject bearer header injection"){try context("https://authority.example",token+"\n").validate()}
    rejects("reject invalid device ID"){try ScreeningManagement(origin:"https://authority.example",publicKeyPEM:pem,deviceID:"bad",deviceToken:token).validate()}
    let cfg=try context().curlConfiguration(port:12345,credential:"scan:11111111-1111-1111-1111-111111111111",payload:URL(fileURLWithPath:"/tmp/private body.json"))
    check("only fixed reputation endpoint",cfg.contains("https://authority.example/api/client/device/screening-reputation"))
    check("proxy pinned to authenticated loopback",cfg.contains("proxy = \"http://127.0.0.1:12345\"") && cfg.contains("proxy-user = \"scan:"))
    check("explicit empty bypass list and HTTPS IPv4",cfg.contains("noproxy = \"\"") && cfg.contains("proto = \"=https\"") && cfg.contains("ipv4"))
    check("bounded response and no redirects or insecure TLS",cfg.contains("max-filesize = 8192") && cfg.contains("max-time = 12") && !cfg.contains("location") && !cfg.contains("insecure"))
    rejects("reject proxy credential config injection"){_ = try context().curlConfiguration(port:12345,credential:"scan:x\nurl=x",payload:URL(fileURLWithPath:"/tmp/x"))}
    rejects("reject payload config injection"){_ = try context().curlConfiguration(port:12345,credential:"scan:11111111-1111-1111-1111-111111111111",payload:URL(fileURLWithPath:"/tmp/x\nurl=x"))}
    var pacer=ScreeningManagementPacer()
    check("first query starts immediately",pacer.delay(now:100)==0)
    check("parallel groups reserve distinct starts",pacer.delay(now:100)==6 && pacer.delay(now:100)==12)
    check("idle queue does not add unnecessary delay",pacer.delay(now:200)==0)
    print("\(count) screening management checks passed")
 }
}
