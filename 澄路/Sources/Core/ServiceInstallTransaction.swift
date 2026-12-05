import Foundation
import CryptoKit
import Darwin

struct ServiceInstallLayout {
    let root:URL
    let launchPlist:URL
    let version:String
    var directory:URL {root.appendingPathComponent("installation")}
    var installed:URL {root.appendingPathComponent("versions/"+version)}
    var targets:[String:URL] {[
        "helper":installed.appendingPathComponent("ChengluHelper"),
        "engine":installed.appendingPathComponent("mihomo"),
        "launch":launchPlist,
        "version":root.appendingPathComponent("installed-version"),
        "state":root.appendingPathComponent("journal.json")
    ]}
}
struct ServiceInstallEffects {
    let registered:()throws->Bool
    let stop:()throws->Void
    let start:()throws->Void
    let healthy:(String?)throws->Bool
}
private struct ServiceInstallFile:Codable {
    let digest:String
    let mode:UInt16
    let group:UInt32
}
private struct ServiceInstallReceipt:Codable {
    let format:Int
    let root:String
    let launch:String
    let version:String
    let wasRegistered:Bool
    let originals:[String:ServiceInstallFile]
    let next:[String:String]
    var phase:String
}

/// Durable replacement of the helper, engine and registration, never network
/// settings. Production passes fixed root paths; tests pass a private temp tree
/// and simulated launchd effects while exercising these actual file operations.
final class ServiceInstallTransaction {
    let layout:ServiceInstallLayout
    private let effects:ServiceInstallEffects
    private let owner=UInt32(geteuid())
    private let fm=FileManager.default
    private let checkpoint:(String)throws->Void
    private let names=["helper","engine","launch","version","state"]
    private var receiptURL:URL {layout.directory.appendingPathComponent("receipt.json")}
    init(layout:ServiceInstallLayout,effects:ServiceInstallEffects,checkpoint:@escaping(String)throws->Void={_ in})throws {
        guard layout.root.isFileURL,layout.launchPlist.isFileURL,layout.root.path.hasPrefix("/"),layout.launchPlist.path.hasPrefix("/"),layout.version.range(of:#"^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$"#,options:.regularExpression) != nil else{throw ChengluError.message("安装事务路径或版本无效。")}
        self.layout=layout;self.effects=effects;self.checkpoint=checkpoint
        for folder in [layout.root,layout.root.appendingPathComponent("versions"),layout.installed,layout.launchPlist.deletingLastPathComponent()] {try directory(folder)}
        if !exists(layout.directory){guard mkdir(layout.directory.path,0o700)==0 else{throw ChengluError.message("不能创建安装恢复目录。")}}
        try directory(layout.directory,privateOnly:true)
    }
    private func exists(_ url:URL)->Bool {var st=stat();return lstat(url.path,&st)==0}
    private func directory(_ url:URL,privateOnly:Bool=false)throws {
        // Validate every existing ancestor without following a symlink, including
        // public but non-writable system parents above the private root.
        guard !url.path.split(separator:"/").contains(where:{$0==".." || $0=="."}) else{throw ChengluError.message("安装路径不能包含相对分段。")}
        var item=url
        while item.path != "/" {
            var st=stat();guard lstat(item.path,&st)==0,(st.st_mode&S_IFMT)==S_IFDIR,
                (st.st_uid==owner || st.st_uid==0),
                (st.st_mode&0o022)==0 || ((st.st_mode&S_ISVTX) != 0 && st.st_uid==0 && item != url)
            else{throw ChengluError.message("安装目录类型、归属或写权限异常："+item.path)}
            if item==url {guard st.st_uid==owner,(!privateOnly || st.st_mode&0o077==0) else{throw ChengluError.message("安装恢复目录不是当前服务的私有目录。")}}
            item=item.deletingLastPathComponent()
        }
    }
    private func locked<T>(_ work:()throws->T)throws->T {
        try directory(layout.directory,privateOnly:true)
        // Outside the removable service tree, so uninstall cannot unlink a lock
        // still held while another installer creates a fresh service directory.
        let lockParent=layout.root.deletingLastPathComponent();try directory(lockParent,privateOnly:true)
        let fd=open(lockParent.appendingPathComponent(".chenglu-system-management.lock").path,O_RDWR|O_CREAT|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw ChengluError.message("无法打开安装锁。")};defer{close(fd)}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==owner,st.st_nlink==1,st.st_mode&0o077==0,flock(fd,LOCK_EX|LOCK_NB)==0 else{throw ChengluError.message("已有安装或管理操作，或安装锁归属异常。")}
        defer{flock(fd,LOCK_UN)};return try work()
    }
    private func read(_ url:URL,limit:Int=256*1024*1024)throws->(Data,ServiceInstallFile) {
        try directory(url.deletingLastPathComponent())
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法读取安装文件或恢复备份。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close()}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==owner,st.st_nlink==1,st.st_size>=0,st.st_size<=limit,st.st_mode&0o7022==0 else{throw ChengluError.message("安装文件类型、权限或大小不正确。")}
        let data=try file.readToEnd() ?? Data()
        return (data,ServiceInstallFile(digest:digest(data),mode:st.st_mode&0o777,group:st.st_gid))
    }
    private func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    private func sync(_ directory:URL)throws {
        let fd=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法同步安装目录。")};defer{close(fd)}
        guard fsync(fd)==0 else{throw ChengluError.message("安装目录同步失败，恢复记录保留。")}
    }
    private func write(_ data:Data,to target:URL,mode:UInt16=0o600,group:UInt32?=nil)throws {
        let parent=target.deletingLastPathComponent();try directory(parent)
        if exists(target){_ = try read(target)}
        let temp=parent.appendingPathComponent(".chenglu-install-"+UUID().uuidString)
        let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600);guard fd>=0 else{throw ChengluError.message("无法写入安装文件。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close();try? fm.removeItem(at:temp)}
        try file.write(contentsOf:data)
        guard fchown(fd,uid_t(owner),gid_t(group ?? UInt32(getegid())))==0,fchmod(fd,mode_t(mode))==0 else{throw ChengluError.message("无法设置安装文件权限。")}
        try file.synchronize();try file.close()
        guard rename(temp.path,target.path)==0 else{throw ChengluError.message("安装文件原子替换失败。")};try sync(parent)
    }
    private func backup(_ name:String)->URL {layout.directory.appendingPathComponent("previous-"+name)}
    private func staged(_ name:String)->URL {layout.directory.appendingPathComponent("next-"+name)}
    private func save(_ value:ServiceInstallReceipt)throws {try write(JSONEncoder().encode(value),to:receiptURL)}
    private func receipt()throws->ServiceInstallReceipt? {
        guard exists(receiptURL) else{return nil}
        let value=try JSONDecoder().decode(ServiceInstallReceipt.self,from:read(receiptURL,limit:65536).0)
        guard value.format==1,value.root==layout.root.path,value.launch==layout.launchPlist.path,value.version.range(of:#"^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$"#,options:.regularExpression) != nil,
            ["prepared","installing","checking","committed","rollbackPending","rolledBack"].contains(value.phase),Set(value.originals.keys).isSubset(of:Set(names)),Set(value.next.keys)==Set(names.dropLast()),
            value.next.values.allSatisfy({$0.range(of:#"^[a-f0-9]{64}$"#,options:.regularExpression) != nil}),
            value.originals.values.allSatisfy({$0.mode&0o7022==0 && $0.digest.range(of:#"^[a-f0-9]{64}$"#,options:.regularExpression) != nil})
        else{throw ChengluError.message("安装恢复记录与本次服务不匹配。")}
        return value
    }
    private func clearFiles()throws {
        // Receipt is deleted last: interrupted cleanup remains distinguishable
        // from an uncommitted replacement. Keep the lock inode for other callers.
        for name in names {for file in [backup(name),staged(name)] where exists(file){_ = try read(file);try fm.removeItem(at:file)}}
        if exists(receiptURL){try fm.removeItem(at:receiptURL)};try sync(layout.directory)
    }
    private func verifyBackups(_ r:ServiceInstallReceipt)throws {
        let targets=ServiceInstallLayout(root:layout.root,launchPlist:layout.launchPlist,version:r.version).targets
        for (name,old) in r.originals {guard try read(backup(name)).1.digest==old.digest else{throw ChengluError.message("旧版本备份校验失败，未覆盖现有文件。")}}
        for name in names where name != "state" {
            if let target=targets[name],exists(target) {
                let actual=try read(target).1.digest
                guard actual==r.originals[name]?.digest || actual==r.next[name] else{throw ChengluError.message("安装目标被其他操作修改，保留备份并停止回滚。")}
            }
        }
    }
    private func rollback(_ original:ServiceInstallReceipt)throws {
        var r=original;try verifyBackups(r);r.phase="rollbackPending";try save(r)
        try effects.stop();try checkpoint("rollback-stopped")
        let targets=ServiceInstallLayout(root:layout.root,launchPlist:layout.launchPlist,version:r.version).targets
        for name in names {
            let target=targets[name]!
            if let old=r.originals[name]{try write(read(backup(name)).0,to:target,mode:old.mode,group:old.group)}
            else if exists(target){_ = try read(target);try fm.removeItem(at:target);try sync(target.deletingLastPathComponent())}
            try checkpoint("restored-"+name)
        }
        if r.wasRegistered {try effects.start();guard try effects.healthy(nil) else{throw ChengluError.message("旧服务文件已恢复，但后台尚未响应；恢复记录保留，请重试安装。")}}
        r.phase="rolledBack";try save(r);try checkpoint("rolled-back");try clearFiles()
    }
    private func recoverLocked()throws {
        guard let r=try receipt() else{try clearFiles();return}
        if ["committed","rolledBack"].contains(r.phase){try clearFiles();return}
        if r.phase=="prepared" {try clearFiles();return} // no stop/replacement was attempted yet
        try rollback(r)
    }
    func recover()throws {try locked{try recoverLocked()}}
    /// Serializes root control/rescue/uninstall with install, restoring any
    /// interrupted idle installation before its caller can start networking.
    func withReadyState<T>(_ body:()throws->T)throws->T {try locked{try recoverLocked();return try body()}}
    func install(helper:Data,engine:Data,launchPlist:Data,validate:()throws->Void={})throws {
        try locked {
            try recoverLocked()
            try validate()
            guard !helper.isEmpty,!engine.isEmpty,helper.count<=256*1024*1024,engine.count<=256*1024*1024,launchPlist.count<=65536 else{throw ChengluError.message("安装组件为空或过大。")}
            let data=["helper":helper,"engine":engine,"launch":launchPlist,"version":Data(layout.version.utf8)]
            var old=[String:ServiceInstallFile]()
            for name in names {if let target=layout.targets[name],exists(target){let value=try read(target);old[name]=value.1;try write(value.0,to:backup(name))}}
            for (name,value) in data {try write(value,to:staged(name));guard try read(staged(name)).1.digest==digest(value) else{throw ChengluError.message("安装暂存组件校验失败。")}}
            var r=ServiceInstallReceipt(format:1,root:layout.root.path,launch:layout.launchPlist.path,version:layout.version,wasRegistered:try effects.registered(),originals:old,next:data.mapValues(digest),phase:"prepared")
            try save(r);try checkpoint("prepared")
            do {
                r.phase="installing";try save(r);try checkpoint("installing")
                try effects.stop();try checkpoint("stopped")
                for name in ["helper","engine","launch"] {
                    let bytes=try read(staged(name)).0;guard digest(bytes)==r.next[name] else{throw ChengluError.message("安装暂存文件已变化。")}
                    try write(bytes,to:layout.targets[name]!,mode:name=="launch" ? 0o644 : 0o755);try checkpoint("installed-"+name)
                }
                r.phase="checking";try save(r);try effects.start();try checkpoint("started")
                guard try effects.healthy(r.next["helper"]) else{throw ChengluError.message("新服务未通过启动确认。")}
                try checkpoint("healthy")
                try write(data["version"]!,to:layout.targets["version"]!);try checkpoint("marked")
                r.phase="committed";try save(r)
            }catch {
                let originalError=error
                do{try rollback(r)}catch{throw ChengluError.message("安装未完成，自动回滚也未完成。备份与恢复记录已保留；请重新执行安装或使用恢复工具。原因："+error.localizedDescription)}
                throw ChengluError.message("安装未完成，已恢复安装前的服务文件与运行状态。原因："+originalError.localizedDescription)
            }
            try checkpoint("committed");try clearFiles()
        }
    }
}
