import Foundation
import Darwin

/// One-use IPv4-loopback receiver. No account, remote callback, cookies or credentials.
final class BrowserLoopbackCheck: @unchecked Sendable {
    let url:URL
    private let descriptor:Int32
    private let token:String
    private let deadline:Date
    private let lock=NSLock()
    private var closed=false
    private var received:[String:Any]?
    init(timeout:TimeInterval=120)throws {
        token=UUID().uuidString+UUID().uuidString;deadline=Date().addingTimeInterval(min(120,max(1,timeout)))
        descriptor=socket(AF_INET,SOCK_STREAM,0)
        guard descriptor>=0 else{throw ChengluError.message("无法创建浏览器本机检测端口。")}
        var address=sockaddr_in();address.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);address.sin_family=sa_family_t(AF_INET);address.sin_addr.s_addr=inet_addr("127.0.0.1");address.sin_port=0
        let fd=descriptor
        guard withUnsafePointer(to:&address,{$0.withMemoryRebound(to:sockaddr.self,capacity:1){bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}})==0,listen(fd,4)==0 else{close(fd);throw ChengluError.message("本机浏览器端口绑定失败。")}
        var length=socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to:&address,{$0.withMemoryRebound(to:sockaddr.self,capacity:1){getsockname(fd,$0,&length)}})==0 else{close(fd);throw ChengluError.message("无法读取浏览器检测端口。")}
        url=URL(string:"http://127.0.0.1:\(UInt16(bigEndian:address.sin_port))/\(token)")!
        DispatchQueue(label:"com.fengyu.chenglu.browser-check").async{self.serve()}
    }
    func cancel(){lock.lock();if !closed{closed=true;shutdown(descriptor,SHUT_RDWR)};lock.unlock()}
    private func state()->(Bool,[String:Any]?){lock.lock();defer{lock.unlock()};return (closed,received)}
    func result()async throws->[String:Any] {
        defer{cancel()}
        while Date()<deadline {
            try Task.checkCancellation();let current=state()
            if let result=current.1{return result}
            if current.0{break};try await Task.sleep(nanoseconds:100_000_000)
        }
        throw ChengluError.message("未收到浏览器回传；检测已关闭，请重新开始。")
    }
    private func serve(){
        defer{lock.lock();closed=true;close(descriptor);lock.unlock()}
        var count=0
        while !state().0,Date()<deadline,count<64 {
            var entry=pollfd(fd:descriptor,events:Int16(POLLIN),revents:0)
            guard poll(&entry,1,200)>0 else{continue}
            let client=accept(descriptor,nil,nil);guard client>=0 else{continue};count+=1
            GuardIPC.configure(client,timeoutSeconds:2)
            let accepted=handle(client);close(client)
            if accepted{return}
        }
    }
    private func send(_ client:Int32,status:String,body:String,type:String="text/plain; charset=utf-8") {
        let bytes=Data(body.utf8)
        var response=Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; connect-src 'self' https://api.ipify.org https://api6.ipify.org; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\n\r\n".utf8);response.append(bytes)
        response.withUnsafeBytes{raw in var offset=0;while offset<raw.count{let count=Darwin.write(client,raw.baseAddress!.advanced(by:offset),raw.count-offset);if count<=0{break};offset+=count}}
    }
    private func handle(_ client:Int32)->Bool {
        var data=Data(),buffer=[UInt8](repeating:0,count:4096)
        let requestDeadline=Date().addingTimeInterval(3)
        var boundary:Range<Data.Index>?
        while data.count<=8192,Date()<requestDeadline {
            let size=Darwin.read(client,&buffer,buffer.count);guard size>0 else{return false};data.append(contentsOf:buffer.prefix(size))
            if let found=data.range(of:Data("\r\n\r\n".utf8)){boundary=found;break}
        }
        guard let boundary,boundary.lowerBound<=8192,let text=String(data:data[..<boundary.lowerBound],encoding:.utf8) else{return false}
        let lines=text.components(separatedBy:"\r\n"),request=lines[0].split(separator:" ")
        var headers=[String:String]()
        for line in lines.dropFirst(){let pair=line.split(separator:":",maxSplits:1);guard pair.count==2 else{return false};let name=pair[0].lowercased();guard headers[name]==nil else{return false};headers[name]=pair[1].trimmingCharacters(in:.whitespaces)}
        let host="127.0.0.1:\(url.port!)",origin="http://"+host
        guard request.count==3,request[2]=="HTTP/1.1",headers["host"]==host,headers["transfer-encoding"]==nil else{send(client,status:"403 Forbidden",body:"Invalid origin");return false}
        if request[0]=="GET",request[1]=="/"+token,headers["origin"]==nil || headers["origin"]==origin {
            send(client,status:"200 OK",body:Self.page,type:"text/html; charset=utf-8");return false
        }
        guard request[0]=="POST",request[1]=="/"+token+"/result",headers["origin"]==origin,headers["content-type"]=="application/json",let size=Int(headers["content-length"] ?? ""),(2...16384).contains(size) else{send(client,status:"403 Forbidden",body:"Invalid callback");return false}
        var body=Data(data[boundary.upperBound...])
        while body.count<size,Date()<requestDeadline{let n=Darwin.read(client,&buffer,min(buffer.count,size-body.count));guard n>0 else{return false};body.append(contentsOf:buffer.prefix(n))}
        guard body.count==size,let raw=try? JSONSerialization.jsonObject(with:body) as? [String:Any],let value=Self.validated(raw) else{send(client,status:"400 Bad Request",body:"Invalid result");return false}
        lock.lock();guard !closed,received==nil else{lock.unlock();return false};received=value;lock.unlock()
        send(client,status:"200 OK",body:"检测结果已交回澄路，可以关闭此页。");return true
    }
    static func validated(_ raw:[String:Any])->[String:Any]? {
        guard Set(raw.keys).isSubset(of:["ipv4","ipv6","candidates","userAgent"]),let ipv4=raw["ipv4"] as? String,ipv4.isEmpty || IPv4.isAddress(ipv4),let ipv6=raw["ipv6"] as? String,ipv6.isEmpty || IPv6.isAddress(ipv6),let candidates=raw["candidates"] as? [String],candidates.count<=128,candidates.allSatisfy({$0.utf8.count<=1024 && !$0.contains("\n")}),let agent=raw["userAgent"] as? String,agent.utf8.count<=512 else{return nil}
        return raw
    }
    static let page="""
    <!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>澄路 · 浏览器实测</title>
    <style>body{font:18px system-ui;max-width:720px;margin:10vh auto;padding:24px;background:#f3f5f7;color:#18282c}button{padding:12px 24px;font:inherit}</style>
    <h1>浏览器出口与 WebRTC 实测</h1><p>本页通过 ipify 查询出口，并向公共 STUN 服务发起候选测试。仅将出口地址、候选和浏览器版本交回本机澄路；不读取账号、Cookie 或会话。</p>
    <button id="start">开始检查</button><p id="status">请保持澄路运行。本页两分钟后失效。</p>
    <script>
    document.getElementById('start').onclick=async()=>{
      const button=document.getElementById('start'),status=document.getElementById('status');button.disabled=true;status.textContent='检测中…';
      const result={ipv4:'',ipv6:'',candidates:[],userAgent:navigator.userAgent.slice(0,512)};
      async function ip(url,key){try{const response=await fetch(url,{credentials:'omit',cache:'no-store',signal:AbortSignal.timeout(8000)});if(response.ok){const text=(await response.text()).trim();if(text.length<64)result[key]=text}}catch{}}
      async function ice(){let pc;try{pc=new RTCPeerConnection({iceServers:[{urls:'stun:stun.cloudflare.com:3478'}]});pc.onicecandidate=e=>{if(e.candidate&&result.candidates.length<128)result.candidates.push(e.candidate.candidate.slice(0,1024))};pc.createDataChannel('test');await pc.setLocalDescription(await pc.createOffer());await new Promise(resolve=>setTimeout(resolve,8000))}catch{}finally{pc?.close()}}
      await Promise.all([ip('https://api.ipify.org','ipv4'),ip('https://api6.ipify.org','ipv6'),ice()]);
      try{const response=await fetch(location.pathname+'/result',{method:'POST',headers:{'Content-Type':'application/json'},credentials:'omit',body:JSON.stringify(result)});status.textContent=response.ok?'结果已交回澄路，本次监听已关闭。':'回传被拒绝，请在澄路重新开始。'}catch{status.textContent='回传未完成或检测已超时，请在澄路重新开始。'}
    };
    </script></html>
    """
}
