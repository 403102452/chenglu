import Foundation
@main struct BrowserLoopbackTests {
 static func main()async throws {
    let server=try BrowserLoopbackCheck(timeout:10,automatic:true);defer{server.cancel()}
    let config=URLSessionConfiguration.ephemeral;config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0];config.timeoutIntervalForRequest=2
    let session=URLSession(configuration:config);defer{session.invalidateAndCancel()}
    func send(_ url:URL,method:String="GET",origin:String?=nil,body:Data?=nil)async throws->(Data,Int){var request=URLRequest(url:url);request.httpMethod=method;request.httpBody=body;if let origin{request.setValue(origin,forHTTPHeaderField:"Origin")};if body != nil{request.setValue("application/json",forHTTPHeaderField:"Content-Type")};let (data,response)=try await session.data(for:request);return (data,(response as! HTTPURLResponse).statusCode)}
    let (page,status)=try await send(server.url)
    precondition(status==200 && String(decoding:page,as:UTF8.self).contains("RTCPeerConnection") && String(decoding:page,as:UTF8.self).contains("document.getElementById('start').click();"));print("PASS loopback page contains browser probe")
    for origin in [BrowserLoopbackCheck.Origin.standalone,.automatic,.repair] {
        let contextual=try BrowserLoopbackCheck(timeout:10,origin:origin);defer{contextual.cancel()}
        let (data,code)=try await send(contextual.url);let html=String(decoding:data,as:UTF8.self)
        precondition(code==200 && html.contains(origin.text) && html.contains("网络基础检查与一分钟深度检查在澄路客户端内执行") && html.contains("浏览器隐私检查报告"))
        print("PASS served page distinguishes \(origin)")
    }
    let wrong=server.url.deletingLastPathComponent().appendingPathComponent("wrong/result")
    let body=try JSONSerialization.data(withJSONObject:["ipv4":"8.8.8.8","ipv6":"","candidates":["candidate:1 1 udp 1 192.168.1.2 9 typ host"],"userAgent":"loopback fixture"])
    let origin="http://127.0.0.1:\(server.url.port!)",callback=server.url.appendingPathComponent("result")
    let reply403=try await send(wrong,method:"POST",origin:origin,body:body);precondition(reply403.1==403);print("PASS wrong token rejected")
    let foreign403=try await send(callback,method:"POST",origin:"https://evil.invalid",body:body);precondition(foreign403.1==403);print("PASS foreign Origin rejected")
    let reply400=try await send(callback,method:"POST",origin:origin,body:Data("{\"ipv4\":true}".utf8));precondition(reply400.1==400);print("PASS malformed result rejected without consuming session")
    let reply200=try await send(callback,method:"POST",origin:origin,body:body);precondition(reply200.1==200)
    let result=try await server.result();precondition(result["ipv4"] as? String=="8.8.8.8");print("PASS one valid callback returned without business service")
    try await Task.sleep(nanoseconds:200_000_000)
    do{_ = try await send(callback,method:"POST",origin:origin,body:body);fatalError("listener remained open")}catch{print("PASS listener closed after one POST")}
    let timeout=try BrowserLoopbackCheck(timeout:1)
    do{_ = try await timeout.result();fatalError("timeout accepted")}catch{print("PASS unused session expires and closes")}
    let cancelled=try BrowserLoopbackCheck();cancelled.cancel()
    do{_ = try await cancelled.result();fatalError("cancel accepted")}catch{print("PASS cancellation closes session")}
    print("11 browser loopback tests passed; no external traffic, PF or DNS writes")
 }
}
