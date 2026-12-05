import Foundation
import Darwin

struct UserRemovalLayout {
    let identifier:String
    let data:URL
    let application:URL
    let extra:[URL]
    var companions:[URL]=[]
    let work:URL
    var receipt:URL {work.appendingPathComponent("receipt.json")}
}
struct UserRemovalEffects {
    let restoreSystem:()async throws->Void
    let stopBackgrounds:()async throws->Void
    let deleteCredential:(UUID)throws->Void
    let trash:(URL)async throws->URL
}
private struct RemovalFile:Codable {
    let path:String
    let inode:UInt64
    let device:Int32
    var staged=false
    var trashing=false
    var removed=false
    var destination:String?
}
private struct RemovalReceipt:Codable {
    let schema:Int
    let owner:UInt32
    let identifier:String
    let data:String
    let application:String
    var items:[RemovalFile]
    let credentialIDs:[UUID]
    var removedCredentials:[UUID]
    var completed=false
}

/// Only handles the current user's files and selected credential IDs. Privileged
/// network restoration and application-specific shutdown are injected effects.
/// A durable receipt outside the data directory allows retry after interruption.
final class UserRemoval {
    private let layout:UserRemovalLayout
    private let fm=FileManager.default
    init(_ layout:UserRemovalLayout)throws {
        let urls=[layout.data,layout.application,layout.work]+layout.extra+layout.companions
        guard !layout.identifier.isEmpty,layout.identifier.count<100,urls.allSatisfy({$0.isFileURL && $0.path.hasPrefix("/") && $0.path != "/" && !$0.path.split(separator:"/").contains(where:{$0==".." || $0=="."})}) else{throw ChengluError.message("卸载目录不正确。")}
        for (i,url) in urls.enumerated(){for other in urls.dropFirst(i+1){guard url.path != other.path,!url.path.hasPrefix(other.path+"/"),!other.path.hasPrefix(url.path+"/") else{throw ChengluError.message("卸载目录相互重叠，未开始清理。")}}}
        self.layout=layout
    }
    private func info(_ url:URL)throws->stat? {
        var st=stat();if lstat(url.path,&st)==0{return st};if errno==ENOENT{return nil};throw ChengluError.message("无法读取卸载目标的文件信息。")
    }
    private func owned(_ url:URL)throws->stat? {
        guard let st=try info(url) else{return nil}
        guard st.st_uid==getuid(),[S_IFDIR,S_IFREG].contains(st.st_mode&S_IFMT),st.st_mode&0o022==0 else{throw ChengluError.message("卸载目标归属、类型或权限不正确："+url.lastPathComponent)}
        if (st.st_mode&S_IFMT)==S_IFREG {guard st.st_nlink==1 else{throw ChengluError.message("卸载目标存在硬链接，未处理。")}}
        return st
    }
    private func privateWork()throws {
        let parent=layout.work.deletingLastPathComponent()
        guard let st=try owned(parent),(st.st_mode&S_IFMT)==S_IFDIR else{throw ChengluError.message("卸载恢复目录的父目录不可用。")}
        if try info(layout.work)==nil {guard mkdir(layout.work.path,0o700)==0 else{throw ChengluError.message("无法创建卸载恢复目录。")}}
        guard let work=try owned(layout.work),(work.st_mode&S_IFMT)==S_IFDIR,work.st_mode&0o077==0 else{throw ChengluError.message("卸载恢复目录不是私有目录。")}
    }
    private func read()throws->RemovalReceipt? {
        guard let st=try owned(layout.receipt) else{return nil}
        guard (st.st_mode&S_IFMT)==S_IFREG,st.st_size<=1_048_576 else{throw ChengluError.message("卸载记录类型或大小不正确。")}
        let r=try JSONDecoder().decode(RemovalReceipt.self,from:Data(contentsOf:layout.receipt))
        let allowed=Set(([layout.data,layout.application]+layout.extra+layout.companions).map(\.path))
        guard r.schema==1,r.owner==getuid(),r.identifier==layout.identifier,r.data==layout.data.path,r.application==layout.application.path,r.items.count<=allowed.count,Set(r.items.map(\.path)).count==r.items.count,r.items.allSatisfy({allowed.contains($0.path)}),r.credentialIDs.count<=1000,Set(r.credentialIDs).count==r.credentialIDs.count,r.removedCredentials.allSatisfy({r.credentialIDs.contains($0)}) else{throw ChengluError.message("卸载恢复记录不属于当前安装，未继续。")}
        return r
    }
    private func save(_ receipt:RemovalReceipt)throws {
        let temporary=layout.work.appendingPathComponent(".receipt-"+UUID().uuidString)
        let fd=open(temporary.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600);guard fd>=0 else{throw ChengluError.message("无法写入卸载恢复记录。")}
        defer{close(fd);try? fm.removeItem(at:temporary)}
        let bytes=try JSONEncoder().encode(receipt)
        try bytes.withUnsafeBytes {p in
            var offset=0
            while offset<bytes.count {let n=Darwin.write(fd,p.baseAddress!.advanced(by:offset),bytes.count-offset);guard n>0 else{throw ChengluError.message("卸载恢复记录写入失败。")};offset+=n}
        }
        guard fsync(fd)==0,rename(temporary.path,layout.receipt.path)==0 else{throw ChengluError.message("卸载恢复记录未能提交。")}
        try syncDirectory(layout.work)
    }
    private func syncDirectory(_ url:URL)throws {let fd=open(url.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法打开卸载目录。")};defer{close(fd)};guard fsync(fd)==0 else{throw ChengluError.message("卸载目录同步失败。")}}
    private func staged(_ index:Int)->URL {layout.work.appendingPathComponent("data-"+String(index))}
    private func same(_ item:RemovalFile,at url:URL)throws->Bool {
        guard let st=try owned(url) else{return false};return UInt64(st.st_ino)==item.inode&&st.st_dev==item.device
    }
    func hasPendingWork()throws->Bool {try read().map{!$0.completed} ?? false}
    func applicationRemovalStarted()throws->Bool {try read()?.items.first(where:{$0.path==layout.application.path})?.trashing ?? false}
    func credentialIDs()throws->[UUID] {
        if let receipt=try read(),!receipt.completed{return receipt.credentialIDs}
        var ids=Set<UUID>()
        func data(_ name:String)throws->Data? {
            let url=layout.data.appendingPathComponent(name)
            guard let st=try owned(url) else{return nil}
            guard (st.st_mode&S_IFMT)==S_IFREG,st.st_size<=1_048_576 else{throw ChengluError.message("凭据索引类型或大小不正确。")}
            return try Data(contentsOf:url)
        }
        if let bytes=try data("profiles.json"){for p in try JSONDecoder().decode([Profile].self,from:bytes){if p.isSubscription{ids.insert(p.id)}}}
        if let bytes=try data("business-device-id") {
            guard let text=String(data:bytes,encoding:.utf8),let id=UUID(uuidString:text.trimmingCharacters(in:.whitespacesAndNewlines)) else{throw ChengluError.message("本机设备凭据索引损坏，未开始清理。")};ids.insert(id)
        }
        return Array(ids)
    }
    func run(credentialIDs:[UUID],effects:UserRemovalEffects)async throws {
        try privateWork()
        let lock=layout.work.appendingPathComponent("lock")
        let fd=open(lock.path,O_RDWR|O_CREAT|O_NOFOLLOW,0o600);guard fd>=0 else{throw ChengluError.message("无法锁定卸载流程。")};defer{close(fd)}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_mode&0o077==0,flock(fd,LOCK_EX|LOCK_NB)==0 else{throw ChengluError.message("另一个卸载流程正在运行，或锁文件归属异常。")};defer{flock(fd,LOCK_UN)}
        var receipt:RemovalReceipt
        if let existing=try read(),!existing.completed{receipt=existing}
        else {
            guard credentialIDs.count<=1000 else{throw ChengluError.message("待清理凭据数量异常。")}
            var items=[RemovalFile]()
            for url in [layout.data]+layout.extra+[layout.application]+layout.companions {
                if let st=try owned(url){items.append(RemovalFile(path:url.path,inode:UInt64(st.st_ino),device:st.st_dev))}
            }
            guard items.contains(where:{$0.path==layout.application.path}) else{throw ChengluError.message("当前应用不在原位置，未开始新的卸载。")}
            receipt=RemovalReceipt(schema:1,owner:getuid(),identifier:layout.identifier,data:layout.data.path,application:layout.application.path,items:items,credentialIDs:Array(Set(credentialIDs)).sorted{$0.uuidString<$1.uuidString},removedCredentials:[])
            try save(receipt)
        }
        // Revalidate live system state even on retry: a previous successful
        // restoration is not proof that nothing restarted in the meantime.
        try await effects.restoreSystem();try await effects.stopBackgrounds()
        let applications=Set(([layout.application]+layout.companions).map(\.path))
        for i in receipt.items.indices where !applications.contains(receipt.items[i].path) && !receipt.items[i].staged {
            let src=URL(fileURLWithPath:receipt.items[i].path),dest=staged(i)
            if try info(src)==nil {
                guard try same(receipt.items[i],at:dest) else{throw ChengluError.message("卸载数据在暂存前丢失，保留恢复记录。")}
            }else {
                guard try same(receipt.items[i],at:src),try info(dest)==nil else{throw ChengluError.message("卸载数据已被其他操作替换，未移动新数据。")}
                guard rename(src.path,dest.path)==0 else{throw ChengluError.message("无法暂存用户数据，尚未删除钥匙串。")}
                try syncDirectory(src.deletingLastPathComponent());try syncDirectory(layout.work)
            }
            receipt.items[i].staged=true;try save(receipt)
        }
        for key in receipt.credentialIDs where !receipt.removedCredentials.contains(key){try effects.deleteCredential(key);receipt.removedCredentials.append(key);try save(receipt)}
        for i in receipt.items.indices where !receipt.items[i].removed {
            let item=receipt.items[i],src=applications.contains(item.path) ? URL(fileURLWithPath:item.path) : staged(i)
            if try info(src)==nil {
                guard item.trashing else{throw ChengluError.message("卸载暂存文件缺失，保留恢复记录。")}
            }else {
                guard try same(item,at:src) else{throw ChengluError.message("卸载目标已经改变，未处理新文件。")}
                receipt.items[i].trashing=true;try save(receipt)
                let destination=try await effects.trash(src)
                guard try info(src)==nil else{throw ChengluError.message("文件仍在原位置，未报告卸载成功。")}
                receipt.items[i].destination=destination.path
            }
            receipt.items[i].removed=true;try save(receipt)
        }
        for url in [layout.data,layout.application]+layout.extra+layout.companions {guard try info(url)==nil else{throw ChengluError.message("卸载过程中又产生了本机数据，请关闭其他客户端后重试；新数据未删除。")}}
        receipt.completed=true;try save(receipt)
    }
}
