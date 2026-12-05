import Foundation
import CryptoKit
import Darwin

struct BusinessAgentPlan {
    let node:URL
    let folder:URL
    let userHome:URL
    let port:Int
    var server:URL {node.deletingLastPathComponent().appendingPathComponent("Business/src/server.mjs")}
    var label:String {"com.fengyu.chenglu.business."+SHA256.hash(data:Data(folder.standardizedFileURL.path.utf8)).prefix(8).map{String(format:"%02x",$0)}.joined()}
    func propertyList()throws->[String:Any] {
        guard (1024...65535).contains(port),[node,folder,userHome].allSatisfy({$0.isFileURL && $0.path.hasPrefix("/") && $0.path.rangeOfCharacter(from:.controlCharacters)==nil}),node.lastPathComponent=="node" else{throw ChengluError.message("业务后台启动路径或端口不正确。")}
        return ["Label":label,"ProgramArguments":[node.path,server.path],"RunAtLoad":true,"KeepAlive":true,"ThrottleInterval":5,"ExitTimeOut":5,"ProcessType":"Background","Umask":63,"StandardOutPath":"/dev/null","StandardErrorPath":"/dev/null","EnvironmentVariables":["PATH":"/usr/bin:/bin","HOME":userHome.path,"CHENGLU_BUSINESS_HOME":folder.path,"CHENGLU_AGENT_MANAGED":"1","PORT":String(port)]]
    }
    static func listenerPID(_ output:String,uid:UInt32)->Int32? {
        var current:Int32?,owners=[Int32:UInt32]()
        for line in output.components(separatedBy:.newlines) {
            if line.hasPrefix("p"){current=Int32(line.dropFirst())}
            else if line.hasPrefix("u"),let pid=current,let owner=UInt32(line.dropFirst()){owners[pid]=owner}
        }
        guard owners.count==1,let (pid,owner)=owners.first,pid>1,owner==uid else{return nil}
        return pid
    }
    func validateFile(_ url:URL)throws->Bool {
        var st=stat()
        guard lstat(url.path,&st)==0 else{if errno==ENOENT{return false};throw ChengluError.message("无法读取业务后台启动项。")}
        guard (st.st_mode & S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_size<65536,owns(try Data(contentsOf:url)) else{throw ChengluError.message("启动项归属或内容不匹配，未覆盖现有文件。")}
        return true
    }
    func owns(_ data:Data)->Bool {
        guard let p=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],p["Label"] as? String==label,let env=p["EnvironmentVariables"] as? [String:String],env["CHENGLU_BUSINESS_HOME"]==folder.path,env["CHENGLU_AGENT_MANAGED"]=="1",env["PORT"]==String(port),env["HOME"]==userHome.path,env["PATH"]=="/usr/bin:/bin",Set(env.keys)==Set(["PATH","HOME","CHENGLU_BUSINESS_HOME","CHENGLU_AGENT_MANAGED","PORT"]),let args=p["ProgramArguments"] as? [String],args.count==2,args[0].hasPrefix("/"),URL(fileURLWithPath:args[0]).lastPathComponent=="node",args[1]==URL(fileURLWithPath:args[0]).deletingLastPathComponent().appendingPathComponent("Business/src/server.mjs").path,p["UserName"]==nil,p["GroupName"]==nil else{return false}
        return true
    }
}
