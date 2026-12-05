import Foundation
import Darwin

enum SpeedDirection:String,Codable,CaseIterable {
    case download,upload
    var title:String{self == .upload ? "上传" : "下载"}
}

struct SpeedContext:Codable,Equatable {
    let profileID:UUID
    let node:String
    let generation:String
    let port:Int
}

enum SpeedTestPolicy {
    static let bytes:Int64=5_000_000
    static func supportsBoundedDownload(_ output:String)->Bool {
        let words=output.split(whereSeparator:{$0.isWhitespace})
        guard words.count>=2,words[0]=="curl" else{return false}
        let parts=words[1].split(separator:".")
        guard parts.count>=3,let major=Int(parts[0]),let minor=Int(parts[1]) else{return false}
        return major>8 || major==8&&minor>=4
    }
    static func sample(status:Int32,output:String,context:SpeedContext,now:Date=Date(),direction:SpeedDirection = .download)throws->SpeedMeasurement {
        let parts=output.split(whereSeparator:{$0.isWhitespace})
        guard status==0,parts.count==3,Int64(parts[0])==bytes,let seconds=Double(parts[1]),seconds.isFinite,seconds>0,seconds<=20.5,parts[2]=="200",!context.node.isEmpty,(1024...65535).contains(context.port) else{throw ChengluError.message("测速未完成，未记录不完整结果。请检查线路后重试。")}
        let sample=SpeedMeasurement(measuredAt:now,node:context.node,bytes:bytes,seconds:seconds,context:context,direction:direction)
        guard sample.valid else{throw ChengluError.message("测速数值无效。")};return sample
    }
    static func current(_ sample:SpeedMeasurement,context:SpeedContext?,now:Date=Date())->Bool {
        guard let context,sample.valid,sample.context==context,sample.node==context.node else{return false}
        let age=now.timeIntervalSince(sample.measuredAt);return age>=0&&age<=900
    }
}

/// Cancellation and the monotonic deadline reap only the caller-owned child.
@MainActor
enum CancellableCommand {
    struct Result {let status:Int32;let output:String}
    static func run(_ executable:String,_ arguments:[String],timeout:TimeInterval)async throws->Result {
        try Task.checkCancellation()
        guard timeout>0,timeout<=30 else{throw ChengluError.message("操作时限不正确。")}
        let file=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-command-"+UUID().uuidString)
        guard FileManager.default.createFile(atPath:file.path,contents:nil,attributes:[.posixPermissions:0o600]) else{throw ChengluError.message("无法准备测速临时文件。")}
        let output=try FileHandle(forWritingTo:file)
        let process=Process();process.executableURL=URL(fileURLWithPath:executable);process.arguments=arguments
        var environment=ProcessInfo.processInfo.environment;environment["LC_ALL"]="C";process.environment=environment
        process.standardOutput=output;process.standardError=output
        defer {
            if process.isRunning{kill(process.processIdentifier,SIGKILL);process.waitUntilExit()}
            try? output.close();try? FileManager.default.removeItem(at:file)
        }
        try process.run()
        let start=DispatchTime.now().uptimeNanoseconds
        while process.isRunning {
            try Task.checkCancellation()
            guard Double(DispatchTime.now().uptimeNanoseconds-start)/1_000_000_000<timeout else{throw ChengluError.message("测速超时，传输已停止。")}
            try await Task.sleep(nanoseconds:25_000_000)
        }
        process.waitUntilExit();try Task.checkCancellation()
        let reader=try FileHandle(forReadingFrom:file);defer{try? reader.close()}
        let data=try reader.read(upToCount:8193) ?? Data()
        guard data.count<=8192 else{throw ChengluError.message("测速返回内容异常。")}
        return Result(status:process.terminationStatus,output:String(decoding:data,as:UTF8.self))
    }
}

@MainActor
enum SpeedDownload {
    static func run(port:Int)async throws->CancellableCommand.Result {
        guard (1024...65535).contains(port) else{throw ChengluError.message("测速代理端口不正确。")}
        let version=try await CancellableCommand.run("/usr/bin/curl",["--disable","--version"],timeout:2)
        guard version.status==0,SpeedTestPolicy.supportsBoundedDownload(version.output) else{throw ChengluError.message("系统curl低于8.4或版本无法确认，不能保证流式下载上限，本次未开始测速。请更新系统后重试。")}
        return try await CancellableCommand.run("/usr/bin/curl",["--disable","-4","--silent","--fail","--proto","=https","--connect-timeout","8","--max-time","20","--max-filesize","5000000","--noproxy","","--proxy","http://127.0.0.1:\(port)","--output","/dev/null","--write-out","%{size_download} %{time_total} %{http_code}","https://speed.cloudflare.com/__down?bytes=5000000"],timeout:22)
    }
}

@MainActor
enum SpeedUpload {
    static func arguments(port:Int,payload:URL)throws->[String] {
        guard (1024...65535).contains(port) else{throw ChengluError.message("测速代理端口不正确。")}
        return ["--disable","-4","--silent","--fail","--proto","=https","--connect-timeout","8","--max-time","20","--max-filesize","65536","--noproxy","","--proxy","http://127.0.0.1:\(port)","--output","/dev/null","--write-out","%{size_upload} %{time_total} %{http_code}","--header","Content-Type: application/octet-stream","--data-binary","@"+payload.path,"https://speed.cloudflare.com/__up?bytes=5000000"]
    }
    static func run(port:Int)async throws->CancellableCommand.Result {
        try Task.checkCancellation()
        let version=try await CancellableCommand.run("/usr/bin/curl",["--disable","--version"],timeout:2)
        guard version.status==0,SpeedTestPolicy.supportsBoundedDownload(version.output) else{throw ChengluError.message("上传测速需要系统 curl 8.4 或更高版本。")}
        // Only synthetic zero bytes leave the device; never files, profiles or credentials.
        let payload=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-upload-"+UUID().uuidString)
        guard FileManager.default.createFile(atPath:payload.path,contents:Data(repeating:0,count:Int(SpeedTestPolicy.bytes)),attributes:[.posixPermissions:0o600]) else{throw ChengluError.message("无法准备上传样本。")}
        defer{try? FileManager.default.removeItem(at:payload)}
        return try await CancellableCommand.run("/usr/bin/curl",arguments(port:port,payload:payload),timeout:22)
    }
}
