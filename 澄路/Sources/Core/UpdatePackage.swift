import Foundation
import CryptoKit
import Darwin

struct UpdateFile:Codable {
    let path:String
    let size:Int64
    let sha256:String
    let executable:Bool
}
struct UpdateManifest:Codable {
    let format:String
    let bundleID:String
    let platform:String
    let architecture:String
    let version:String
    let build:Int
    let minimumOS:Int
    let createdAt:Double
    let expiresAt:Double
    let notes:String
    let files:[UpdateFile]
    var totalSize:Int64 {files.reduce(0){$0+$1.size}}
    static func versionParts(_ version:String)throws->[Int] {
        guard version.range(of:#"^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$"#,options:.regularExpression) != nil else{throw ChengluError.message("更新版本格式无效。")}
        return version.split(separator:".").map{Int($0)!}
    }
    func validate(now:Date=Date())throws {
        guard format=="chenglu-update-v1",["com.fengyu.chenglu","com.fengyu.chenglu.qa","com.fengyu.chenglu.recovery"].contains(bundleID),platform=="macos",architecture=="arm64",(1...2_000_000_000).contains(build),(14...100).contains(minimumOS),notes.utf8.count<=6000,!files.isEmpty,files.count<=4096,createdAt.isFinite,expiresAt.isFinite,createdAt<=now.timeIntervalSince1970+300,expiresAt>now.timeIntervalSince1970,expiresAt>createdAt,expiresAt-createdAt<=90*86400 else{throw ChengluError.message("更新清单的格式、平台或有效期不正确。")}
        _ = try Self.versionParts(version)
        var seen=Set<String>();var total:Int64=0
        for entry in files {
            let parts=entry.path.split(separator:"/",omittingEmptySubsequences:false)
            guard entry.path.utf8.count<=240,entry.path.hasPrefix("Contents/"),entry.path.range(of:#"^[A-Za-z0-9_./-]+$"#,options:.regularExpression) != nil,parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}),entry.size>=0,entry.size<=256*1024*1024,entry.sha256.range(of:#"^[0-9a-f]{64}$"#,options:.regularExpression) != nil,seen.insert(entry.path.lowercased()).inserted else{throw ChengluError.message("更新文件路径、大小、摘要或大小写唯一性无效。")}
            total+=entry.size;guard total<=512*1024*1024 else{throw ChengluError.message("更新包超过512 MiB限制。")}
        }
        for path in seen {
            let parts=path.split(separator:"/");var parent=""
            for part in parts.dropLast(){parent += (parent.isEmpty ? "" : "/")+part;guard !seen.contains(parent) else{throw ChengluError.message("更新包文件与目录路径冲突。")}}
        }
        let required=["Contents/Info.plist","Contents/MacOS/Chenglu","Contents/MacOS/ChengluHelper","Contents/MacOS/ChengluCLI","Contents/MacOS/ChengluUpdater","Contents/Resources/node","Contents/Resources/mihomo","Contents/Resources/update-public-key.b64"]
        guard required.allSatisfy({path in files.contains{$0.path==path}}) else{throw ChengluError.message("更新包缺少客户端运行组件。")}
        for path in required.filter({$0.hasPrefix("Contents/MacOS/") || $0.hasSuffix("/node") || $0.hasSuffix("/mihomo")}) {
            guard files.contains(where:{$0.path==path && $0.executable && $0.size>0}) else{throw ChengluError.message("更新运行组件缺少执行权限或内容。")}
        }
    }
    func requireUpgrade(bundleID:String,currentBuild:Int,currentVersion:String,minimumBuild:Int,osMajor:Int,now:Date=Date())throws {
        try validate(now:now)
        let next=try Self.versionParts(version),current=try Self.versionParts(currentVersion)
        guard self.bundleID==bundleID,build>currentBuild,build>=minimumBuild,!next.lexicographicallyPrecedes(current),minimumOS<=osMajor else{throw ChengluError.message("更新不适用于此客户端，或版本低于已接受版本。")}
    }
}

/// A signed index followed by raw file bytes. No archive links, modes, scripts,
/// compression, or platform-specific extraction semantics are interpreted.
enum UpdatePackage {
    static let magic=Data("CHLUPD01".utf8)
    static func keyID(_ publicKey:Data)->String {SHA256.hash(data:publicKey).prefix(8).map{String(format:"%02x",$0)}.joined()}
    static func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    static func verifyEnvelope(_ data:Data,publicKey:Data,now:Date=Date())throws->UpdateManifest {
        guard data.count<=1024*1024,publicKey.count==32 else{throw ChengluError.message("更新签名公钥或清单长度无效。")}
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:data)
        guard envelope.keyId==keyID(publicKey),let payload=Data(base64Encoded:envelope.payload),payload.count<=512*1024,let signature=Data(base64Encoded:envelope.signature),signature.count==64,try Curve25519.Signing.PublicKey(rawRepresentation:publicKey).isValidSignature(signature,for:payload) else{throw ChengluError.message("更新发布签名不可信，未安装。")}
        guard let object=try JSONSerialization.jsonObject(with:payload) as? [String:Any],Set(object.keys)==Set(["format","bundleID","platform","architecture","version","build","minimumOS","createdAt","expiresAt","notes","files"]),let entries=object["files"] as? [[String:Any]],entries.allSatisfy({Set($0.keys)==Set(["path","size","sha256","executable"])}) else{throw ChengluError.message("更新清单包含未知字段。")}
        let manifest=try JSONDecoder().decode(UpdateManifest.self,from:payload);try manifest.validate(now:now);return manifest
    }
    private static func read(_ file:FileHandle,count:Int)throws->Data {
        var data=Data();while data.count<count {guard let chunk=try file.read(upToCount:count-data.count),!chunk.isEmpty else{throw ChengluError.message("更新包被截断。")};data.append(chunk)};return data
    }
    @discardableResult static func verify(_ url:URL,publicKey:Data,extractTo destination:URL?=nil,now:Date=Date())throws->UpdateManifest {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法打开更新包。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close()}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_size>=12,st.st_size<=513*1024*1024 else{throw ChengluError.message("更新包必须是大小受限的普通文件。")}
        let prefix=try read(file,count:12)
        guard prefix.prefix(8)==magic else{throw ChengluError.message("不是澄路签名更新包。")}
        let length=prefix.suffix(4).reduce(0){($0<<8)|Int($1)}
        guard (1...1024*1024).contains(length) else{throw ChengluError.message("更新包清单长度无效。")}
        let manifest=try verifyEnvelope(read(file,count:length),publicKey:publicKey,now:now)
        guard Int64(12+length)+manifest.totalSize==st.st_size else{throw ChengluError.message("更新包长度与签名清单不一致。")}
        let fm=FileManager.default;var created=false,complete=false
        defer{if created,!complete,let destination{try? fm.removeItem(at:destination)}}
        if let destination {
            var parent=stat();guard lstat(destination.deletingLastPathComponent().path,&parent)==0,(parent.st_mode&S_IFMT)==S_IFDIR,parent.st_uid==getuid() else{throw ChengluError.message("更新暂存目录必须属于当前用户。")}
            guard mkdir(destination.path,0o700)==0 else{throw ChengluError.message("更新暂存目录已存在或无法创建。")};created=true
        }
        for entry in manifest.files {
            var output:FileHandle?
            if let destination {
                let target=destination.appendingPathComponent(entry.path)
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let out=open(target.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
                guard out>=0 else{throw ChengluError.message("不能独占写入更新文件。")};output=FileHandle(fileDescriptor:out,closeOnDealloc:true)
            }
            defer{try? output?.close()}
            var remaining=entry.size,hash=SHA256()
            while remaining>0 {let chunk=try read(file,count:Int(min(remaining,1024*1024)));hash.update(data:chunk);try output?.write(contentsOf:chunk);remaining-=Int64(chunk.count)}
            guard hash.finalize().map({String(format:"%02x",$0)}).joined()==entry.sha256 else{throw ChengluError.message("更新文件摘要不匹配，未安装。")}
            if let output {try output.synchronize();guard fchmod(output.fileDescriptor,entry.executable ? 0o755 : 0o644)==0 else{throw ChengluError.message("无法设置更新文件权限。")};try output.close()}
        }
        complete=true;return manifest
    }
}
