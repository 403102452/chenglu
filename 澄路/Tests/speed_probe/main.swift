import Foundation
import Darwin

@main
struct SpeedProbe {
    @MainActor static func main()async throws {
        let args=CommandLine.arguments
        if args.count>=3,["--download","--upload"].contains(args[1]),let port=Int(args[2]) {
            let task=Task{try await args[1]=="--upload" ? SpeedUpload.run(port:port) : SpeedDownload.run(port:port)}
            if args.contains("--cancel"){try await Task.sleep(nanoseconds:500_000_000);task.cancel()}
            do{let r=try await task.value;print("status=\(r.status) output=\(r.output)");exit(r.status==0 ? 0 : 2)}
            catch is CancellationError{print("cancelled");exit(3)}
            catch{print("failed");exit(4)}
        }
        var passed=0
        func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};passed+=1;print("PASS "+name)}
        func rejects(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{passed+=1;print("PASS "+name)}}
        let context=SpeedContext(profileID:UUID(),node:"Line A",generation:UUID().uuidString,port:18790),now=Date()
        check("streaming byte limit requires a supported known curl version",!SpeedTestPolicy.supportsBoundedDownload("curl 8.3.0 test") && SpeedTestPolicy.supportsBoundedDownload("curl 8.4.0 test") && SpeedTestPolicy.supportsBoundedDownload("curl 9.0.0 test") && !SpeedTestPolicy.supportsBoundedDownload("unknown"))
        let sample=try SpeedTestPolicy.sample(status:0,output:"5000000 2.5 200",context:context,now:now)
        check("speed uses actual bytes and elapsed time with current route identity",sample.megabitsPerSecond==16&&SpeedTestPolicy.current(sample,context:context,now:now))
        for output in ["4999999 2.5 200","5000000 0 200","5000000 nan 200","5000000 inf 200","5000000 1e-320 200","5000000 21 200","5000000 2.5 302","5000000 2.5 200 garbage"] {
            rejects("incomplete or malformed transfer is rejected: "+output){_ = try SpeedTestPolicy.sample(status:0,output:output,context:context)}
        }
        rejects("nonzero process exit rejects apparently valid statistics"){_ = try SpeedTestPolicy.sample(status:22,output:"5000000 2.5 200",context:context)}
        let routes=[SpeedContext(profileID:UUID(),node:context.node,generation:context.generation,port:context.port),SpeedContext(profileID:context.profileID,node:"Line B",generation:context.generation,port:context.port),SpeedContext(profileID:context.profileID,node:context.node,generation:UUID().uuidString,port:context.port),SpeedContext(profileID:context.profileID,node:context.node,generation:context.generation,port:19890)]
        check("profile, line, session and port changes invalidate a historical result",routes.allSatisfy{!SpeedTestPolicy.current(sample,context:$0,now:now)})
        check("old, future and disconnected results do not pass current diagnostics",!SpeedTestPolicy.current(sample,context:context,now:now.addingTimeInterval(901)) && !SpeedTestPolicy.current(sample,context:context,now:now.addingTimeInterval(-1)) && !SpeedTestPolicy.current(sample,context:nil,now:now))
        var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(sample)) as! [String:Any];legacy.removeValue(forKey:"context")
        let old=try JSONDecoder().decode(SpeedMeasurement.self,from:JSONSerialization.data(withJSONObject:legacy))
        check("legacy saved result remains readable but cannot pass current diagnostics",old.valid&&old.context==nil && !SpeedTestPolicy.current(old,context:context,now:now))
        let upload=try SpeedTestPolicy.sample(status:0,output:"5000000 2.5 200",context:context,now:now,direction:.upload)
        check("upload statistics preserve direction and measured route",upload.transferDirection == .upload && upload.megabitsPerSecond==16 && upload.context==context)
        let command=try SpeedUpload.arguments(port:18790,payload:URL(fileURLWithPath:"/tmp/synthetic sample"))
        check("upload is bounded synthetic POST through current local proxy",command.contains("@/tmp/synthetic sample") && command.contains("http://127.0.0.1:18790") && command.contains("%{size_upload} %{time_total} %{http_code}") && command.last=="https://speed.cloudflare.com/__up?bytes=5000000" && !command.contains("--location") && !command.contains("--insecure") && command.contains("20") && command.contains("65536"))
        rejects("invalid upload port cannot fall back to direct"){_ = try SpeedUpload.arguments(port:0,payload:URL(fileURLWithPath:"/tmp/fixture"))}
        var oldDirection=try JSONSerialization.jsonObject(with:JSONEncoder().encode(sample)) as! [String:Any];oldDirection.removeValue(forKey:"direction")
        check("legacy speed samples remain downloads",try JSONDecoder().decode(SpeedMeasurement.self,from:JSONSerialization.data(withJSONObject:oldDirection)).transferDirection == .download)
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-speed-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false);defer{try? FileManager.default.removeItem(at:folder)}
        let pidFile=folder.appendingPathComponent("pid")
        let code="import os,sys,time;open(sys.argv[1],'w').write(str(os.getpid()));time.sleep(20)"
        let task=Task{try await CancellableCommand.run("/usr/bin/python3",["-c",code,pidFile.path],timeout:25)}
        for _ in 0..<100 {if FileManager.default.fileExists(atPath:pidFile.path){break};try await Task.sleep(nanoseconds:20_000_000)}
        let pid=Int32(try String(contentsOf:pidFile,encoding:.utf8))!
        let cancelledAt=Date();task.cancel();var cancelled=false
        do{_ = try await task.value}catch is CancellationError{cancelled=true}
        check("cancellation reaps the actual owned child promptly",cancelled&&kill(pid,0) != 0&&Date().timeIntervalSince(cancelledAt)<2)
        try FileManager.default.removeItem(at:pidFile)
        var timedOut=false
        do{_ = try await CancellableCommand.run("/usr/bin/python3",["-c",code,pidFile.path],timeout:0.5)}catch{timedOut=true}
        let timedPID=Int32(try String(contentsOf:pidFile,encoding:.utf8))!
        check("deadline reaps the owned child before returning",timedOut&&kill(timedPID,0) != 0)
        try FileManager.default.removeItem(at:pidFile)
        let preCancelled=Task{try await CancellableCommand.run("/usr/bin/python3",["-c",code,pidFile.path],timeout:25)};preCancelled.cancel()
        do{_ = try await preCancelled.value}catch{}
        check("already cancelled task never launches the child",!FileManager.default.fileExists(atPath:pidFile.path))
        let result=try await CancellableCommand.run("/usr/bin/python3",["-c","print('5000000 2.5 200')"],timeout:5)
        check("ordinary completion preserves transfer statistics",try SpeedTestPolicy.sample(status:result.status,output:result.output,context:context).megabitsPerSecond==16)
        print("\(passed) speed policy and child-process checks passed")
    }
}
