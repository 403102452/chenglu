import Foundation

@main struct ScreeningTests {
 @MainActor static func main()async throws {
    let a=CommandLine.arguments
    if a.count==8,["--scan","--cancel"].contains(a[1]) {
        let source=try Data(contentsOf:URL(fileURLWithPath:a[2])),nodes=try NodeScreeningPolicy.rawNodes(source)
        let task=Task {try await NodeScreeningRunner.run(nodes:nodes,source:source,profileID:UUID(),target:.claude,engine:URL(fileURLWithPath:a[3]),helper:URL(fileURLWithPath:a[4]),root:URL(fileURLWithPath:a[5]),fixtureOrigin:a[6],reportID:UUID(uuidString:"11111111-1111-1111-1111-111111111111")!,sourceDigest:String(repeating:"a",count:64)){_,_ in}}
        if a[1]=="--cancel" {try await Task.sleep(nanoseconds:800_000_000);task.cancel();do{_ = try await task.value;fatalError("cancel completed") }catch is CancellationError{print("Cancelled and cleaned up");return}}
        let report=try await task.value;try JSONEncoder().encode(report).write(to:URL(fileURLWithPath:a[7]));print("Scanned fixture nodes");return
    }
    var count=0
    func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};count+=1;print("PASS "+name)}
    func rejects(_ name:String,_ f:()throws->Void){do{try f();fatalError(name)}catch{count+=1;print("PASS "+name)}}
    let bindingFolder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:bindingFolder,withIntermediateDirectories:true)
    defer{try? FileManager.default.removeItem(at:bindingFolder)}
    let bindingFile=bindingFolder.appendingPathComponent("business-device-id")
    do{_ = try ScreeningBinding.deviceID(at:bindingFile);fatalError("missing binding accepted")}
    catch{check("missing binding gives actionable device guidance",error.localizedDescription==ScreeningBinding.guidance)}
    try Data("invalid".utf8).write(to:bindingFile)
    rejects("malformed binding cannot reach credential lookup"){_ = try ScreeningBinding.deviceID(at:bindingFile)}
    let boundDevice=UUID()
    try Data((boundDevice.uuidString+"\n").utf8).write(to:bindingFile)
    check("valid binding tolerates trailing newline",try ScreeningBinding.deviceID(at:bindingFile)==boundDevice)
    let node:[String:Any]=["name":"Fixture","type":"socks5","server":"127.0.0.1","port":12345],other:[String:Any]=["name":"Fixture","type":"socks5","server":"127.0.0.1","port":12346]
    let id=try NodeScreeningPolicy.identity(node),oid=try NodeScreeningPolicy.identity(other)
    let hopping:[String:Any]=["name":"Hy2","type":"hysteria2","server":"example.com","port":13248,"ports":"28000-28999","hop-interval":30,"password":"fixture"]
    let pinned=try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[hopping]]))[0]
    check("hysteria hopping pins an advertised port without broad PF rules",pinned["port"] as? Int==28000 && pinned["ports"]==nil && pinned["hop-interval"]==nil)
    check("hysteria normalized identity stays stable",try NodeScreeningPolicy.identity(hopping)==NodeScreeningPolicy.identity(pinned))
    for invalid in ["0","65536","30-20","1,,2","1-2-3","443;all","-1"] {
        rejects("reject invalid hopping range "+invalid){_ = try NodePolicy.fixedHysteriaPort(invalid)}
    }
    func evaluate(_ addresses:[String]=["8.8.8.8","8.8.8.8","8.8.8.8"],_ status:Int?=200,_ challenge:Bool=false,_ times:[Double]=[0.1,0.2,0.15])->NodeScreeningResult{NodeScreeningPolicy.evaluate(id:id,name:"Fixture",addresses:addresses,country:"US",latencies:times,targetStatus:status,challenge:challenge)}
    check("consistent sampled IPv4 and entry success pass basic checks only",evaluate().verdict == .passed && evaluate().reason.contains("未验证"))
    check("YouTube uses its own HTTPS target",ScreeningTarget.youtube.url=="https://www.youtube.com/")
    check("403 retains transport evidence without passing site",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],403).transportAvailable && evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],403).siteNeedsBrowser && evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],403).verdict == .unknown)
    check("one failed observation stays unknown",evaluate(["8.8.8.8","8.8.8.8"]).verdict == .unknown)
    check("no connectivity samples are not mislabeled dirty IP",evaluate([],nil).verdict == .unknown)
    check("different observed exit is excluded from fixed IP pool",evaluate(["8.8.8.8","1.1.1.1","8.8.8.8"]).verdict == .excluded)
    check("private exit is excluded",evaluate(Array(repeating:"192.168.1.1",count:3)).verdict == .excluded)
    check("IPv6 exit cannot pass IPv4 policy",evaluate(Array(repeating:"2001:4860:4860::8888",count:3)).verdict == .excluded)
    for status in [301,302,401,403,429,500] {check("HTTP \(status) is unconfirmed rather than account ban",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],status).verdict == .unknown)}
    check("rate limit explains waiting without exit rotation",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],429).reason.contains("不自动轮换出口"))
    check("server error preserves successful egress evidence",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],503).reason.contains("出口探测已成功"))
    check("authentication requirement does not invent account evidence",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],401).reason.contains("未登录探针"))
    check("challenge on HTTP 200 is not a pass",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],200,true).verdict == .unknown)
    check("nonfinite measurements are rejected",evaluate(["8.8.8.8","8.8.8.8","8.8.8.8"],200,false,[.nan,0.2,0.3]).verdict == .unknown)
    let data=try JSONSerialization.data(withJSONObject:["proxies":[node,other]]),profile=UUID(),now=Date()
    let second=NodeScreeningResult(id:oid,name:"Fixture",verdict:.passed,reason:"fixture",ipv4:"1.1.1.1",country:"AU",latencies:[0.1,0.1,0.1],httpStatus:200)
    let report=NodeScreeningReport(profileID:profile,sourceDigest:NodeScreeningPolicy.digest(data),target:.claude,measuredAt:now,results:[evaluate(),second])
    let filtered=try NodeScreeningPolicy.rawNodes(NodeScreeningPolicy.filtered([node,other],report:report,source:data,profileID:profile,exit:"8.8.8.8",now:now))
    check("filter never includes another IP group",filtered.count==1 && filtered[0]["port"] as? Int==12345)
    check("report groups by observed exit",report.exits==["1.1.1.1","8.8.8.8"])
    rejects("changed subscription invalidates report"){_ = try NodeScreeningPolicy.filtered([node],report:report,source:Data("changed".utf8),profileID:profile,exit:"8.8.8.8",now:now)}
    rejects("report cannot move between profiles"){_ = try NodeScreeningPolicy.filtered([node],report:report,source:data,profileID:UUID(),exit:"8.8.8.8",now:now)}
    rejects("24 hour report expiry blocks a new connection"){_ = try NodeScreeningPolicy.filtered([node],report:report,source:data,profileID:profile,exit:"8.8.8.8",now:now.addingTimeInterval(86401))}
    rejects("future timestamp is not accepted"){_ = try NodeScreeningPolicy.filtered([node],report:report,source:data,profileID:profile,exit:"8.8.8.8",now:now.addingTimeInterval(-1))}
    rejects("empty candidate set cannot fall back direct"){_ = try NodeScreeningPolicy.filtered([other],report:report,source:data,profileID:profile,exit:"8.8.8.8",now:now)}
    let bytes=try NodeScreeningPolicy.filtered([node,node],report:report,source:data,profileID:profile,exit:"8.8.8.8",now:now)
    check("identical duplicate nodes cannot multiply candidates",try NodeScreeningPolicy.rawNodes(bytes).count==1)
    let cfg=try JSONSerialization.jsonObject(with:NodeScreeningRunner.config(nodes:[node],mixed:12345,controller:12346,secret:"test-secret",credential:"scan:test")) as! [String:Any]
    check("probe core binds loopback and disables TUN",cfg["bind-address"] as? String=="127.0.0.1" && (cfg["tun"] as? [String:Bool])?["enable"]==false)
    check("probe traffic has no direct or automatic fallback",cfg["rules"] as? [String]==["MATCH,SCREENING"] && ((cfg["proxy-groups"] as? [[String:Any]])?[0]["proxies"] as? [String])==["Fixture"])
    check("proxy listener requires ephemeral credentials",cfg["authentication"] as? [String]==["scan:test"])
    let decoded=try JSONDecoder().decode(NodeScreeningReport.self,from:JSONEncoder().encode(report))
    check("persisted report preserves source binding and observed verdict",decoded.current(source:data,profileID:profile,now:now) && decoded.results[0].verdict == .passed)
    for code in [200,401,403,429,503] {
        let row=NodeScreeningPolicy.evaluate(id:"fixture",name:"line",addresses:["8.8.8.8","8.8.8.8","8.8.8.8"],country:"US",latencies:[0.1,0.2,0.1],targetStatus:code,challenge:code==403)
        check("line health independent of HTTP \(code)",row.lineVerdict == .passed)
        if code != 200{check("strict site admission remains separate \(code)",row.verdict == .unknown)}
    }
    let incomplete=NodeScreeningPolicy.evaluate(id:"fixture",name:"line",addresses:["8.8.8.8"],country:nil,latencies:[0.1],targetStatus:200,challenge:false)
    check("incomplete requests never pass line health",incomplete.lineVerdict == .unknown)
    let changed=NodeScreeningPolicy.evaluate(id:"fixture",name:"line",addresses:["8.8.8.8","1.1.1.1","8.8.8.8"],country:nil,latencies:[0.1,0.1,0.1],targetStatus:200,challenge:false)
    check("changing exit never passes fixed line health",changed.lineVerdict == .excluded)
    print("\(count) node screening checks passed")
 }
}
