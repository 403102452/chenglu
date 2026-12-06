import Foundation
import Darwin

/// One-use IPv4-loopback receiver. No account, remote callback, cookies or credentials.
final class BrowserLoopbackCheck: @unchecked Sendable {
    enum Origin {case standalone,automatic,repair
        var text:String {switch self{case .standalone:return "本次任务：浏览器隐私检查（单独运行）";case .automatic:return "本次任务：连接后自动检查 · 浏览器步骤";case .repair:return "本次任务：防护修复与复检 · 浏览器步骤（3/4）"}}
    }
    let url:URL
    private let descriptor:Int32
    private let token:String
    private let deadline:Date
    private let lock=NSLock()
    private var closed=false
    private var received:[String:Any]?
    private let automatic:Bool
    private let origin:Origin
    init(timeout:TimeInterval=120,automatic:Bool=false,origin:Origin = .standalone)throws {
        self.automatic=automatic
        self.origin=origin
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
            let contextual=Self.page.replacingOccurrences(of:Origin.standalone.text,with:self.origin.text)
            let page=automatic ? contextual.replacingOccurrences(of:"</script>",with:"document.getElementById('start').click();</script>") : contextual
            send(client,status:"200 OK",body:page,type:"text/html; charset=utf-8");return false
        }
        guard request[0]=="POST",request[1]=="/"+token+"/result",headers["origin"]==origin,headers["content-type"]=="application/json",let size=Int(headers["content-length"] ?? ""),(2...16384).contains(size) else{send(client,status:"403 Forbidden",body:"Invalid callback");return false}
        var body=Data(data[boundary.upperBound...])
        while body.count<size,Date()<requestDeadline{let n=Darwin.read(client,&buffer,min(buffer.count,size-body.count));guard n>0 else{return false};body.append(contentsOf:buffer.prefix(n))}
        guard body.count==size,let raw=try? JSONSerialization.jsonObject(with:body) as? [String:Any],let value=Self.validated(raw) else{send(client,status:"400 Bad Request",body:"Invalid result");return false}
        lock.lock();guard !closed,received==nil else{lock.unlock();return false};received=value;lock.unlock()
        send(client,status:"200 OK",body:"检测结果已交回澄路，可以关闭此页。");return true
    }
    static func validated(_ raw:[String:Any])->[String:Any]? {
        guard Set(raw.keys).isSubset(of:["ipv4","ipv6","candidates","userAgent","ipv4State","ipv6State","webrtcState"]),let ipv4=raw["ipv4"] as? String,ipv4.isEmpty || IPv4.isAddress(ipv4),let ipv6=raw["ipv6"] as? String,ipv6.isEmpty || IPv6.isAddress(ipv6),let candidates=raw["candidates"] as? [String],candidates.count<=128,candidates.allSatisfy({$0.utf8.count<=1024 && !$0.contains("\n")}),let agent=raw["userAgent"] as? String,agent.utf8.count<=512 else{return nil}
        for key in ["ipv4State","ipv6State","webrtcState"] {
            if let value=raw[key] {guard let state=value as? String,["complete","error","timeout","unsupported"].contains(state) else{return nil}}
        }
        return raw
    }
    static let page="""
    <!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>澄路 · 浏览器实测</title>
    <style>body{font:18px system-ui;max-width:720px;margin:10vh auto;padding:24px;background:#f3f5f7;color:#18282c}button{padding:12px 24px;font:inherit}#results{white-space:pre-wrap;line-height:1.8;border:1px solid #bbc5c8;border-radius:12px;padding:20px;font:inherit} @media(prefers-color-scheme:dark){body{background:#172125;color:#f2f5f6}button{background:#26363b;color:#f2f5f6}}</style>
    <p id="task">本次任务：浏览器隐私检查（单独运行）</p><h1>浏览器隐私检查</h1>
    <p>本页只检测这个浏览器的 IPv4、IPv6 和 WebRTC。网络基础检查与一分钟深度检查在澄路客户端内执行；线路体检在单独的节点窗口执行。</p>
    <p>检测结束后，结果自动交回澄路的“浏览器隐私检查报告”。本页完成不代表其他检查也已完成。</p>
    <details><summary>查看检测方法与数据范围</summary><p>本页通过 ipify 查询出口，并向公共 STUN 服务发起候选测试。仅将出口地址、候选和浏览器版本交回本机澄路；不读取账号、Cookie 或会话。</p></details>
    <button id="start">开始检查</button><p id="status" role="status" aria-live="polite">请保持澄路运行。本页两分钟后失效。</p><pre id="results" aria-live="polite">本次将检查 IPv4、IPv6 和 WebRTC 三项。</pre>
    <script>
    document.getElementById('start').onclick=async()=>{
      const button=document.getElementById('start'),status=document.getElementById('status');button.disabled=true;status.textContent='检测中…';
      const result={ipv4:'',ipv6:'',candidates:[],userAgent:navigator.userAgent.slice(0,512),ipv4State:'timeout',ipv6State:'timeout',webrtcState:'timeout'};
      let sealed=false,pc;
      async function ip(url,key){try{const response=await fetch(url,{credentials:'omit',cache:'no-store',signal:AbortSignal.timeout(8000)});if(sealed)return;if(response.ok){const text=(await response.text()).trim();if(!sealed&&text.length<64){result[key]=text;result[key+'State']='complete'}}else result[key+'State']='error'}catch{if(!sealed)result[key+'State']='error'}}
      async function ice(){try{if(!window.RTCPeerConnection){result.webrtcState='unsupported';return}pc=new RTCPeerConnection({iceServers:[{urls:'stun:stun.cloudflare.com:3478'}]});pc.onicecandidate=e=>{if(!sealed&&e.candidate&&result.candidates.length<128)result.candidates.push(e.candidate.candidate.slice(0,1024))};pc.createDataChannel('test');await pc.setLocalDescription(await pc.createOffer());await new Promise(resolve=>{if(pc.iceGatheringState==='complete'){resolve();return}pc.onicegatheringstatechange=()=>{if(pc.iceGatheringState==='complete')resolve()};setTimeout(resolve,8000)});if(!sealed)result.webrtcState=pc.iceGatheringState==='complete'?'complete':'timeout'}catch{if(!sealed)result.webrtcState='error'}finally{pc?.close()}}
      await Promise.race([Promise.all([ip('https://api.ipify.org','ipv4'),ip('https://api6.ipify.org','ipv6'),ice()]),new Promise(resolve=>setTimeout(resolve,11000))]);
      sealed=true;pc?.close();status.textContent='采集结束，正在将结果交回澄路…';
      const reflected=result.candidates.filter(x=>x.includes(' typ srflx')).length;
      document.getElementById('results').textContent=[
        'IPv4：'+(result.ipv4?'已取得出口 '+result.ipv4:'未取得出口（超时或检测服务无响应）'),
        'IPv6：'+(result.ipv6?'已取得出口 '+result.ipv6:'未取得地址；客户端将结合本机 IPv6 条件判断，不直接算通过'),
        'WebRTC：'+(result.webrtcState==='unsupported'?'浏览器不支持':result.webrtcState==='complete'?'采集结束，取得 '+reflected+' 个公网反射候选':'采集'+(result.webrtcState==='error'?'失败':'超时')+'，取得 '+reflected+' 个公网反射候选'),
        '以上是本次采集结果；是否与固定出口一致、如何处理，请查看澄路安全检查报告。'
      ].join('\\n');
      try{const response=await fetch(location.pathname+'/result',{method:'POST',headers:{'Content-Type':'application/json'},credentials:'omit',signal:AbortSignal.timeout(5000),body:JSON.stringify(result)});status.textContent=response.ok?'检查已结束，结果已交回澄路。请返回“安全检查”查看待处理项目；未取得证据的项目会单独说明。':'回传被拒绝，请在澄路重新开始。'}catch{status.textContent='回传未完成或检测已超时，请在澄路重新开始。'}
    };
    </script></html>
    """
}
