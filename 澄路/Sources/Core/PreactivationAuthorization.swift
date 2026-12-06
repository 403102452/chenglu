import Foundation
import Security
import Darwin

/// A root-owned grant for one console user and one exact hardened app build.
/// Scope is selected by the root-owned grant filename and endpoint policy.
/// The legacy preactivation file permits only idle <-> preactivation transitions.
struct PreactivationGrant:Codable {
    var schema=1
    let uid:UInt32
    let codeHash:Data
    static func read(_ url:URL,owner:uid_t=0)throws->Self {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("尚未授权此版本的防护开关。")};defer{close(fd)}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_uid==owner,st.st_nlink==1,st.st_mode&0o077==0,st.st_size>0,st.st_size<4096 else{throw ChengluError.message("防护开关授权记录归属或权限无效。")}
        let value=try JSONDecoder().decode(Self.self,from:GuardIPC.readExactly(fd,Int(st.st_size)))
        guard value.schema==1,value.uid>0,[20,32,48].contains(value.codeHash.count) else{throw ChengluError.message("防护开关授权记录无效。")}
        return value
    }
    func permits(uid:UInt32,console:UInt32,codeHash:Data)->Bool {
        uid>0 && uid==console && uid==self.uid && codeHash==self.codeHash
    }
}

enum PreactivationAuthorization {
    private static func hash(_ code:SecStaticCode)throws->Data {
        guard SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),nil)==errSecSuccess else{throw ChengluError.message("澄路程序签名校验失败，请重新安装可信版本。")}
        var info:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,let info=info as? [String:Any],
              let hash=info[kSecCodeInfoUnique as String] as? Data,
              let flags=info[kSecCodeInfoFlags as String] as? NSNumber,
              flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue != 0 else{throw ChengluError.message("免重复授权需要启用运行时保护的澄路版本。")}
        let entitlements=info[kSecCodeInfoEntitlementsDict as String] as? [String:Any] ?? [:]
        for key in ["com.apple.security.get-task-allow","com.apple.security.cs.disable-library-validation","com.apple.security.cs.allow-dyld-environment-variables","com.apple.security.cs.allow-unsigned-executable-memory"] {
            guard (entitlements[key] as? Bool) != true else{throw ChengluError.message("此程序的调试权限不适用于防护开关授权。")}
        }
        return hash
    }
    static func installedAppHash(_ bundle:URL)throws->Data {
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL,SecCSFlags(),&code)==errSecSuccess,let code else{throw ChengluError.message("无法核验待授权的澄路程序。")}
        return try hash(code)
    }
    static func peerHash(socket:Int32)throws->Data {
        // Kernel-supplied audit token includes PID version: a recycled PID or a
        // caller-supplied path/UID cannot impersonate the approved executable.
        var token=Data(count:32);var size=socklen_t(token.count)
        let result=token.withUnsafeMutableBytes {getsockopt(socket,SOL_LOCAL,LOCAL_PEERTOKEN,$0.baseAddress,&size)}
        guard result==0,size==32 else{throw ChengluError.message("无法核验防护请求的进程身份。")}
        return try runningHash(auditToken:token)
    }
    static func runningHash(auditToken:Data)throws->Data {
        guard auditToken.count==32 else{throw ChengluError.message("进程身份凭据无效。")}
        var guest:SecCode?
        guard SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributeAudit as String:auditToken] as CFDictionary,SecCSFlags(),&guest)==errSecSuccess,let guest,
              SecCodeCheckValidity(guest,SecCSFlags(rawValue:kSecCSStrictValidate),nil)==errSecSuccess else{throw ChengluError.message("防护请求不来自有效的澄路程序。")}
        var code:SecStaticCode?
        guard SecCodeCopyStaticCode(guest,SecCSFlags(),&code)==errSecSuccess,let code else{throw ChengluError.message("无法读取防护请求的程序签名。")}
        return try hash(code)
    }
}

enum PreactivationControlPolicy {
    static func validate(_ request:[String:Any],uid:UInt32,console:UInt32,owner:UInt32,desired:String,trusted:Bool)throws->Bool {
        guard trusted,uid>0,uid==console else{throw ChengluError.message("请先授权当前版本的澄路防护开关。")}
        guard Set(request.keys)==["action","enabled"],request["action"] as? String=="preactivation-set",
              let value=request["enabled"] as? NSNumber,CFGetTypeID(value)==CFBooleanGetTypeID() else{throw ChengluError.message("防护开关请求格式不正确。")}
        guard ["idle","preactivation"].contains(desired),(desired=="idle" || owner==uid) else{throw ChengluError.message("当前不是本用户的开通前阻断会话，请使用对应连接的恢复操作。")}
        return value.boolValue
    }
}
