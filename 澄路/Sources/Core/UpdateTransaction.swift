import Foundation
import CryptoKit
import Darwin

struct UpdateApplication:Codable {
    let bundleID:String
    let version:String
    let build:Int
}
struct UpdateReceipt:Codable {
    let format:Int
    let target:String
    let keyID:String
    let previous:UpdateApplication
    let previousFiles:[UpdateFile]
    let next:UpdateManifest
    var candidate:String?=nil
    var phase:String
    let preparedAt:Date
}

/// Unprivileged same-volume replacement. The caller must stop its own running
/// client and services before install, then confirm only after a new launch.
/// An unconfirmed replacement is restored by recover(). Never modifies the
/// privileged helper, network settings, or business database.
final class UpdateTransaction {
    let target:URL
    let directory:URL
    let publicKey:Data
    private let fm=FileManager.default
    private let afterStep:(String)throws->Void
    private var journal:URL {directory.appendingPathComponent("receipt.json")}
    private var stage:URL {directory.appendingPathComponent("staged.app")}
    private var backup:URL {directory.appendingPathComponent("previous.app")}
    private var failed:URL {directory.appendingPathComponent("failed.app")}
    init(target:URL,publicKey:Data,afterStep:@escaping(String)throws->Void={_ in})throws {
        guard getuid() != 0,publicKey.count==32,target.pathExtension=="app" else{throw ChengluError.message("更新仅支持当前用户拥有的应用，不以管理员身份替换。")}
        let parent=target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        self.target=parent.appendingPathComponent(target.lastPathComponent)
        self.publicKey=publicKey;self.afterStep=afterStep
        directory=parent.appendingPathComponent(".chenglu-update-"+UpdatePackage.digest(Data(self.target.path.utf8)).prefix(16))
        try ownedDirectory(parent,privateOnly:false)
        if !exists(directory){guard mkdir(directory.path,0o700)==0 else{throw ChengluError.message("无法创建更新恢复目录。")}}
        try ownedDirectory(directory,privateOnly:true)
    }
    private func exists(_ url:URL)->Bool {var st=stat();return lstat(url.path,&st)==0}
    private func ownedDirectory(_ url:URL,privateOnly:Bool)throws {
        var st=stat();guard lstat(url.path,&st)==0,(st.st_mode&S_IFMT)==S_IFDIR,st.st_uid==getuid(),(st.st_mode & (privateOnly ? 0o077 : 0o022))==0 else{throw ChengluError.message("更新目录归属、类型或写权限不安全。")}
    }
    private func locked<T>(_ body:()throws->T)throws->T {
        try ownedDirectory(directory,privateOnly:true)
        let fd=open(directory.appendingPathComponent("lock").path,O_RDWR|O_CREAT|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw ChengluError.message("无法打开更新锁。")};defer{close(fd)}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,(st.st_mode&0o077)==0 else{throw ChengluError.message("更新锁归属异常。")}
        // The newly launched client polls its receipt while the parent confirms
        // it. Brief contention is expected, not evidence of a failed launch.
        let deadline=CaptivePolicy.continuousSeconds()+2
        while flock(fd,LOCK_EX|LOCK_NB) != 0 {
            let reason=errno
            guard [EWOULDBLOCK,EAGAIN,EINTR].contains(reason),CaptivePolicy.continuousSeconds()<deadline else{throw ChengluError.message("已有更新操作，暂时无法取得更新锁。")}
            Thread.sleep(forTimeInterval:0.01)
        }
        defer{flock(fd,LOCK_UN)}
        var current=stat(),opened=stat()
        guard lstat(directory.appendingPathComponent("lock").path,&current)==0,fstat(fd,&opened)==0,current.st_ino==opened.st_ino,current.st_dev==opened.st_dev,opened.st_nlink==1,opened.st_uid==getuid(),(opened.st_mode&0o077)==0 else{throw ChengluError.message("等待期间更新锁身份发生变化。")}
        return try body()
    }
    private func read(_ url:URL,limit:Int=4*1024*1024)throws->Data {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法读取更新恢复记录。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close()}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_size<=limit,st.st_size>=0,(st.st_mode&0o022)==0 else{throw ChengluError.message("更新记录不是可信的本机普通文件。")}
        return try file.readToEnd() ?? Data()
    }
    private func syncDirectory(_ url:URL)throws {
        let fd=open(url.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法同步更新目录。")};defer{close(fd)}
        guard fsync(fd)==0 else{throw ChengluError.message("更新目录同步失败，恢复记录保留。")}
    }
    private func atomic(_ data:Data,to url:URL)throws {
        let temp=directory.appendingPathComponent(".write-"+UUID().uuidString)
        let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600);guard fd>=0 else{throw ChengluError.message("无法写入更新恢复记录。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close();try? fm.removeItem(at:temp)}
        try file.write(contentsOf:data);try file.synchronize();try file.close()
        guard rename(temp.path,url.path)==0 else{throw ChengluError.message("无法提交更新恢复记录。")};try syncDirectory(directory)
    }
    private func move(_ from:URL,_ to:URL)throws {
        guard !exists(to),rename(from.path,to.path)==0 else{throw ChengluError.message("无法原子替换应用；已有文件与恢复记录已保留。")}
        try syncDirectory(directory);try syncDirectory(target.deletingLastPathComponent())
    }
    private func receipt()throws->UpdateReceipt? {
        guard exists(journal) else{return nil}
        let value=try JSONDecoder().decode(UpdateReceipt.self,from:read(journal))
        guard value.format==1,value.target==target.path,value.keyID==UpdatePackage.keyID(publicKey),value.previous.bundleID==value.next.bundleID,["preparing","prepared","cancelled","installing","installed","confirmed","rollbackPending","rolledBack"].contains(value.phase) else{throw ChengluError.message("更新恢复记录与当前应用不匹配。")}
        if let candidate=value.candidate {guard candidate.range(of:#"^\.candidate-[0-9A-Fa-f-]{36}\.app$"#,options:.regularExpression) != nil else{throw ChengluError.message("更新暂存记录的路径无效。")}}
        return value
    }
    private func save(_ receipt:UpdateReceipt)throws {try atomic(JSONEncoder().encode(receipt),to:journal)}
    private func floor()throws->Int {
        let url=directory.appendingPathComponent("accepted-build.json");guard exists(url) else{return 0}
        let value=try JSONDecoder().decode([String:Int].self,from:read(url));guard value.count==1,let build=value["build"],(0...2_000_000_000).contains(build) else{throw ChengluError.message("更新最低构建记录无效。")};return build
    }
    private func application(_ app:URL)throws->UpdateApplication {
        try ownedDirectory(app,privateOnly:false)
        let info=try PropertyListSerialization.propertyList(from:read(app.appendingPathComponent("Contents/Info.plist"),limit:65536),format:nil)
        guard let dictionary=info as? [String:Any],let id=dictionary["CFBundleIdentifier"] as? String,["com.fengyu.chenglu","com.fengyu.chenglu.qa","com.fengyu.chenglu.recovery"].contains(id),let version=dictionary["CFBundleShortVersionString"] as? String,let buildString=dictionary["CFBundleVersion"] as? String,let build=Int(buildString),build>0,dictionary["CFBundleExecutable"] as? String=="Chenglu",let embedded=Data(base64Encoded:String(decoding:try read(app.appendingPathComponent("Contents/Resources/update-public-key.b64"),limit:128),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),embedded==publicKey else{throw ChengluError.message("应用标识、版本或内置更新公钥不正确。")}
        _ = try UpdateManifest.versionParts(version)
        return UpdateApplication(bundleID:id,version:version,build:build)
    }
    private func codeSignature(_ app:URL)throws {
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/codesign");p.arguments=["--verify","--deep","--strict",app.path]
        p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        try p.run();let deadline=CaptivePolicy.continuousSeconds()+30
        while p.isRunning && CaptivePolicy.continuousSeconds()<deadline{Thread.sleep(forTimeInterval:0.03)}
        if p.isRunning{p.terminate();Thread.sleep(forTimeInterval:0.1);if p.isRunning{kill(p.processIdentifier,SIGKILL)};p.waitUntilExit();throw ChengluError.message("应用签名检查超时。")}
        p.waitUntilExit();guard p.terminationStatus==0 else{throw ChengluError.message("应用代码签名验证失败。")}
    }
    private func inventory(_ app:URL)throws->[UpdateFile] {
        try ownedDirectory(app,privateOnly:false)
        guard let rootPointer=realpath(app.path,nil) else{throw ChengluError.message("无法定位应用目录。")}
        let rootPath=String(cString:rootPointer);free(rootPointer)
        guard let walk=fm.enumerator(at:app,includingPropertiesForKeys:nil,options:[]) else{throw ChengluError.message("无法检查应用文件。")}
        var result=[UpdateFile](),total:Int64=0
        for case let file as URL in walk {
            var st=stat();guard lstat(file.path,&st)==0,st.st_uid==getuid(),(st.st_mode&0o022)==0 else{throw ChengluError.message("应用文件归属或写权限异常。")}
            if (st.st_mode&S_IFMT)==S_IFDIR{continue}
            guard (st.st_mode&S_IFMT)==S_IFREG,st.st_nlink==1,st.st_size>=0,st.st_size<=256*1024*1024 else{throw ChengluError.message("应用含链接、特殊文件或过大文件。")}
            guard let pointer=realpath(file.path,nil) else{throw ChengluError.message("无法定位应用文件。")}
            let resolved=String(cString:pointer);free(pointer)
            guard resolved.hasPrefix(rootPath+"/") else{throw ChengluError.message("应用文件离开了应用目录。")}
            let path=String(resolved.dropFirst(rootPath.count+1));guard path.hasPrefix("Contents/"),result.count<4096 else{throw ChengluError.message("应用文件布局不受支持。")}
            total+=st.st_size;guard total<=512*1024*1024 else{throw ChengluError.message("应用超过更新容量限制。")}
            let fd=open(file.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法读取应用文件。")}
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? handle.close()}
            var opened=stat();guard fstat(fd,&opened)==0,opened.st_ino==st.st_ino,opened.st_dev==st.st_dev else{throw ChengluError.message("检查期间应用文件发生变化。")}
            var hash=SHA256(),count:Int64=0
            while let chunk=try handle.read(upToCount:1024*1024),!chunk.isEmpty{count+=Int64(chunk.count);guard count<=st.st_size else{throw ChengluError.message("检查期间文件大小发生变化。")};hash.update(data:chunk)}
            guard count==st.st_size else{throw ChengluError.message("应用文件被截断。")}
            result.append(UpdateFile(path:path,size:count,sha256:hash.finalize().map{String(format:"%02x",$0)}.joined(),executable:(st.st_mode&0o111) != 0))
        }
        return result.sorted{$0.path<$1.path}
    }
    private func matches(_ app:URL,_ files:[UpdateFile])throws {
        let actual=try inventory(app),expected=files.sorted{$0.path<$1.path}
        guard actual.count==expected.count,zip(actual,expected).allSatisfy({$0.path==$1.path && $0.size==$1.size && $0.sha256==$1.sha256 && $0.executable==$1.executable}) else{throw ChengluError.message("应用与已验证文件记录不一致，停止替换。")}
    }
    func status()throws->UpdateReceipt? {try locked{try receipt()}}
    func minimumBuild()throws->Int {try locked{try floor()}}
    private func signalURL(_ kind:String,_ token:String)throws->URL {
        guard ["ready","ack","result"].contains(kind),UUID(uuidString:token) != nil,token.count==36 else{throw ChengluError.message("更新握手标识无效。")}
        return directory.appendingPathComponent(kind+"-"+token+".json")
    }
    func writeSignal(_ kind:String,token:String,value:[String:String])throws {try locked{try atomic(JSONEncoder().encode(value),to:signalURL(kind,token))}}
    func readSignal(_ kind:String,token:String)throws->[String:String]? {try locked{let url=try signalURL(kind,token);return exists(url) ? try JSONDecoder().decode([String:String].self,from:read(url,limit:8192)) : nil}}
    @discardableResult func prepare(package:URL)throws->UpdateReceipt {try locked {
        if let previous=try receipt(),!["confirmed","rolledBack","cancelled"].contains(previous.phase){throw ChengluError.message("存在未完成的更新，请先恢复或完成该更新。")}
        let current=try application(target);try codeSignature(target)
        let previousFiles=try inventory(target)
        let candidate=directory.appendingPathComponent(".candidate-"+UUID().uuidString+".app")
        defer{try? fm.removeItem(at:candidate)}
        let next=try UpdatePackage.verify(package,publicKey:publicKey,extractTo:candidate)
        try next.requireUpgrade(bundleID:current.bundleID,currentBuild:current.build,currentVersion:current.version,minimumBuild:floor(),osMajor:ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        let candidateInfo=try application(candidate)
        guard candidateInfo.bundleID==next.bundleID,candidateInfo.version==next.version,candidateInfo.build==next.build else{throw ChengluError.message("签名清单与应用版本不一致。")}
        try codeSignature(candidate);try matches(candidate,next.files)
        // Recheck after extraction; do not save a receipt for a moving target.
        try matches(target,previousFiles)
        if let old=try receipt(),exists(backup){try UpdateLaunch.requireNoProcesses(backup);try matches(backup,old.previousFiles);try fm.removeItem(at:backup)}
        if exists(stage){throw ChengluError.message("发现未登记的暂存应用，请检查恢复目录。")}
        // Retain failed builds for inspection; never remove an unrelated tree.
        if exists(failed){throw ChengluError.message("恢复目录中保留了失败版本，请先导出并清理后再更新。")}
        var value=UpdateReceipt(format:1,target:target.path,keyID:UpdatePackage.keyID(publicKey),previous:current,previousFiles:previousFiles,next:next,candidate:candidate.lastPathComponent,phase:"preparing",preparedAt:Date())
        try save(value);try afterStep("preparing")
        try move(candidate,stage);try afterStep("stageMoved")
        value.phase="prepared";try save(value);try afterStep("prepared");return value
    }}
    @discardableResult func install()throws->UpdateReceipt {try locked {
        guard var value=try receipt(),value.phase=="prepared" else{throw ChengluError.message("没有可安装的已验证更新。")}
        try value.next.requireUpgrade(bundleID:value.previous.bundleID,currentBuild:value.previous.build,currentVersion:value.previous.version,minimumBuild:floor(),osMajor:ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        try matches(target,value.previousFiles);try matches(stage,value.next.files);try codeSignature(stage)
        value.phase="installing";try save(value);try afterStep("installing")
        try move(target,backup);try afterStep("oldMoved")
        try move(stage,target);try afterStep("newMoved")
        value.phase="installed";try save(value);try afterStep("installed");return value
    }}
    @discardableResult func confirm()throws->UpdateReceipt {try locked {
        guard var value=try receipt(),value.phase=="installed" else{throw ChengluError.message("没有等待启动确认的更新。")}
        try matches(target,value.next.files);try codeSignature(target)
        try atomic(JSONEncoder().encode(["build":max(try floor(),value.next.build)]),to:directory.appendingPathComponent("accepted-build.json"))
        value.phase="confirmed";try save(value);try afterStep("confirmed");return value
    }}
    @discardableResult func recover()throws->UpdateReceipt? {try locked {
        guard var value=try receipt() else{return nil}
        if value.phase=="preparing" {
            try matches(target,value.previousFiles)
            if !exists(stage),let name=value.candidate {
                let candidate=directory.appendingPathComponent(name)
                if exists(candidate){try matches(candidate,value.next.files);try codeSignature(candidate);try move(candidate,stage)}
            }
            if exists(stage){try matches(stage,value.next.files);try codeSignature(stage);value.phase="prepared"}
            else{value.phase="cancelled"}
            try save(value);return value
        }
        if ["installing","installed","rollbackPending"].contains(value.phase){return try restore(value)}
        return value
    }}
    @discardableResult func rollback()throws->UpdateReceipt {try locked {
        guard let value=try receipt(),["confirmed","installed","installing","rollbackPending"].contains(value.phase) else{throw ChengluError.message("没有可恢复的上一版本。")}
        return try restore(value)
    }}
    /// Cancel a staged update or remove only verified files from a completed
    /// rollback. This is separate from rollback so failed files remain inspectable.
    @discardableResult func discard()throws->UpdateReceipt {try locked {
        guard var value=try receipt(),["prepared","cancelled","rolledBack"].contains(value.phase) else{throw ChengluError.message("当前更新尚不能清理，请先完成恢复。")}
        try matches(target,value.previousFiles)
        for url in [stage,failed] where exists(url){try UpdateLaunch.requireNoProcesses(url);try matches(url,value.next.files);try fm.removeItem(at:url)}
        if value.phase=="prepared"{value.phase="cancelled"};try save(value);return value
    }}
    private func restore(_ original:UpdateReceipt)throws->UpdateReceipt {
        var value=original
        if exists(backup){try matches(backup,value.previousFiles);try codeSignature(backup)}
        else {
            // A crash after previous.app -> target but before journal commit.
            try matches(target,value.previousFiles);try codeSignature(target)
            value.phase="rolledBack";try save(value);return value
        }
        if exists(target){try matches(target,value.next.files);guard !exists(failed) else{throw ChengluError.message("失败版本保存位置已占用，恢复记录保留。")}}
        value.phase="rollbackPending";try save(value);try afterStep("rollbackPending")
        if exists(target){try move(target,failed);try afterStep("failedMoved")}
        try move(backup,target);try afterStep("previousRestored")
        value.phase="rolledBack";try save(value);return value
    }
}
