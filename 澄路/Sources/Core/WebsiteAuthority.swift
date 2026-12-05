import Foundation
import CryptoKit
import Darwin

struct WebsiteAuthority:Codable {
    let origin:String
    let publicKeyPEM:String
    let instanceId:String
    var localTest:Bool?=nil
    static func read(_ folder:URL)throws->Self {
        let file=folder.appendingPathComponent("website-authority.json")
        let fd=open(file.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{throw ChengluError.message("无法安全读取官网授权配置。")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? handle.close()}
        var st=stat()
        guard fstat(fd,&st)==0,(st.st_mode & S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_mode & 0o077==0,st.st_size>=0,st.st_size<=8192 else{throw ChengluError.message("官网授权配置须为当前用户的私有常规文件。")}
        let data=try handle.read(upToCount:8193) ?? Data()
        guard data.count<=8192 else{throw ChengluError.message("官网授权配置过大。")}
        let value=try JSONDecoder().decode(Self.self,from:data)
        guard let url=URLComponents(string:value.origin),url.user==nil,url.password==nil,url.query==nil,url.fragment==nil,(url.path.isEmpty || url.path=="/"),url.host?.isEmpty==false,
              ((url.scheme=="https" && value.localTest != true) || (value.localTest==true && url.scheme=="http" && url.host=="127.0.0.1")),
              value.instanceId.range(of:#"^\w[\w-]{15,79}$"#,options:.regularExpression) != nil
        else{throw ChengluError.message("官网授权地址或实例标识无效。")}
        let key=value.publicKeyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:key),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]) else{throw ChengluError.message("官网授权公钥无效。")}
        _ = try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        return value
    }
}
