import Foundation
import Darwin

/// User-requested, one-minute observation. Stores counts and probe outcomes only,
/// never packet payloads, URLs, or a packet capture file.
final class GuardObservation {
    private let lock=NSLock()
    private var value:[String:Any]=["state":"none"]
    private var running=false
    func status()->[String:Any] {lock.lock();defer{lock.unlock()};return value}
    func start(interface:String,generation:String,physicalIPv4:String?)throws {
        lock.lock();defer{lock.unlock()}
        guard !running else{throw ChengluError.message("已有一分钟深度检查正在进行。")}
        guard interface.range(of:#"^(en|bridge)[0-9]+$"#,options:.regularExpression) != nil else{throw ChengluError.message("无法确认物理接口。")}
        running=true
        let id=UUID().uuidString,started=Date().timeIntervalSince1970
        value=["id":id,"state":"running","generation":generation,"interface":interface,"startedAt":started,"durationSeconds":60]
        DispatchQueue.global(qos:.utility).async {
            var result=self.observe(interface:interface,physicalIPv4:physicalIPv4)
            result["id"]=id;result["generation"]=generation;result["interface"]=interface;result["startedAt"]=started;result["finishedAt"]=Date().timeIntervalSince1970;result["state"]="complete"
            self.lock.lock();self.value=result;self.running=false;self.lock.unlock()
        }
    }
    private final class Counts {
        let lock=NSLock();var ipv6=0;var ipv4=0;var lines=0;var stderr="";var buffer=""
        func read(_ data:Data,error:Bool){lock.lock();defer{lock.unlock()};let text=String(decoding:data,as:UTF8.self)
            if error{stderr=String((stderr+text).suffix(8192));return}
            buffer+=text;let parts=buffer.components(separatedBy:"\n");buffer=String((parts.last ?? "").suffix(4096))
            for line in parts.dropLast(){lines+=1;if line.contains(" IP6 "){ipv6+=1}else if line.contains(" IP "){ipv4+=1}}
        }
        func ready()->Bool{lock.lock();defer{lock.unlock()};return stderr.contains("listening on ")}
        func report()->[String:Any]{lock.lock();defer{lock.unlock()};let dropped=stderr.components(separatedBy:.newlines).first(where:{$0.contains("packets dropped by kernel")}).flatMap{Int($0.split(separator:" ").first ?? "")};return ["capturedHeaders":lines,"ipv6Headers":ipv6,"ipv4ProbeHeaders":ipv4,"captureStarted":stderr.contains("listening on "),"droppedByKernel":dropped ?? -1]}
    }
    private func observe(interface:String,physicalIPv4:String?)->[String:Any] {
        let counts=Counts(),out=Pipe(),err=Pipe(),capture=Process()
        capture.executableURL=URL(fileURLWithPath:"/usr/sbin/tcpdump")
        capture.arguments=["-n","-l","-q","-s","96","-i",interface,"ip6 or (host 1.1.1.1 and (port 53 or port 443))"]
        capture.standardInput=FileHandle.nullDevice;capture.standardOutput=out;capture.standardError=err
        out.fileHandleForReading.readabilityHandler={h in let d=h.availableData;if !d.isEmpty{counts.read(d,error:false)}}
        err.fileHandleForReading.readabilityHandler={h in let d=h.availableData;if !d.isEmpty{counts.read(d,error:true)}}
        defer{out.fileHandleForReading.readabilityHandler=nil;err.fileHandleForReading.readabilityHandler=nil;try? out.fileHandleForReading.close();try? err.fileHandleForReading.close()}
        do {try capture.run()}catch{return ["captureStarted":false,"error":"无法启动物理接口观察；未作通过结论。"]}
        let begin=Date()
        for _ in 0..<20{if counts.ready() || !capture.isRunning{break};Thread.sleep(forTimeInterval:0.05)}
        var probes=[String:Any]()
        if counts.ready(){
            let base=["--silent","--fail","--max-time","3","--noproxy","*","--interface",interface]
            for (name,args) in [("directIPv4",["-4"]+base+["https://1.1.1.1/cdn-cgi/trace"]),("directIPv6",["-6"]+base+["https://[2606:4700:4700::1111]/cdn-cgi/trace"])] {
                let r=try? SystemCommand.run("/usr/bin/curl",args,timeout:5)
                probes[name]=["completed":r != nil,"succeeded":r?.code==0,"exitCode":r?.code ?? -1]
            }
            if let ip=physicalIPv4,IPv4.isAddress(ip) {
                for transport in ["udp","tcp"] {
                    let r=try? SystemCommand.run("/usr/bin/dig",["-b",ip,"@1.1.1.1","example.com","A","+time=2","+tries=1","+comments",transport=="tcp" ? "+tcp" : "+notcp"],timeout:4)
                    probes["dns"+transport]=["completed":r != nil,"succeeded":r?.code==0 && r?.output.contains("status: NOERROR")==true,"exitCode":r?.code ?? -1]
                }
            }
        }
        while capture.isRunning && Date().timeIntervalSince(begin)<60{Thread.sleep(forTimeInterval:0.2)}
        if capture.isRunning{kill(capture.processIdentifier,SIGINT);for _ in 0..<20{if !capture.isRunning{break};Thread.sleep(forTimeInterval:0.05)};if capture.isRunning{kill(capture.processIdentifier,SIGKILL)}}
        capture.waitUntilExit()
        // Read only the bounded residual pipe data after the writer has exited.
        out.fileHandleForReading.readabilityHandler=nil;err.fileHandleForReading.readabilityHandler=nil
        counts.read(out.fileHandleForReading.readDataToEndOfFile(),error:false);counts.read(err.fileHandleForReading.readDataToEndOfFile(),error:true)
        var result=counts.report();result["observedSeconds"]=Date().timeIntervalSince(begin);result["probes"]=probes;return result
    }
}
