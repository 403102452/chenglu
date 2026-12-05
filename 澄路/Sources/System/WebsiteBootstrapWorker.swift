import Foundation
import Darwin

enum WebsiteBootstrapWorker {
    static var folder:URL{GuardPaths.runtime.appendingPathComponent("website-bootstrap")}
    static var input:URL{folder.appendingPathComponent("request.json")}
    static var output:URL{folder.appendingPathComponent("response.json")}
    static var config:URL{folder.appendingPathComponent("request.curl")}
    static var body:URL{folder.appendingPathComponent("activation.json")}
    static func run(activation:Bool=false)throws->Never {
        guard getuid()==0,geteuid()==0,getppid()>1,UpdateLaunch.processPath(getppid())==GuardPaths.helper.path,getgrgid(PFPolicy.managementGID)==nil else{throw ChengluError.message("官网管理请求只允许系统守护调用。")}
        let fd=open(input.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);guard fd>=0 else{throw ChengluError.message("管理请求不可读。")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? handle.close()};var st=stat()
        guard fstat(fd,&st)==0,st.st_uid==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_mode&0o777==0o600,st.st_nlink==1,st.st_size<=16384 else{throw ChengluError.message("管理请求归属无效。")}
        let data=try handle.read(upToCount:16385) ?? Data();guard data.count<=16384 else{throw ChengluError.message("管理请求过大。")}
        let configuration:String
        if activation {
            let request=try JSONDecoder().decode(WebsiteActivationRequest.self,from:data);try request.validate()
            guard try request.intent.installation==MachineIdentity.installation() else{throw ChengluError.message("激活请求不属于本机。")}
            try GuardPaths.write(request.intent.body(),to:body)
            configuration=try request.curlConfiguration(body:body,output:output)
        }else{
            let request=try JSONDecoder().decode(WebsiteBootstrapRequest.self,from:data);try request.validate()
            configuration=try request.curlConfiguration(output:output)
        }
        try FileManager.default.removeItem(at:input)
        let version=try SystemCommand.checked("/usr/bin/curl",["--disable","--version"],timeout:2)
        guard SpeedTestPolicy.supportsBoundedDownload(version) else{throw ChengluError.message("管理请求需要 curl 8.4 或更高版本。")}
        try GuardPaths.write(Data(),to:output);try GuardPaths.write(Data(configuration.utf8),to:config)
        var group=gid_t(PFPolicy.managementGID)
        guard setgroups(1,&group)==0,setgid(group)==0,getgid()==group,getegid()==group else{throw ChengluError.message("无法设置受限管理身份。")}
        let limit=min(Int(getdtablesize()),65536);if limit>3{for fd in 3..<limit{close(Int32(fd))}}
        let arguments=["/usr/bin/curl","--disable","--config",config.path],strings=arguments.map{strdup($0)}+[nil]
        strings.withUnsafeBufferPointer{_ = execv("/usr/bin/curl",$0.baseAddress!)}
        throw ChengluError.message("受限官网管理程序无法启动。")
    }
}
