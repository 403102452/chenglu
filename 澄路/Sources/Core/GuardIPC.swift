import Foundation
import Darwin

// Length-prefixed local transport. No TCP management listener or user-supplied socket path.
enum GuardIPC {
    static let path = "/var/run/com.fengyu.chenglu.sock"
    static let maximum = 4 * 1024 * 1024
    static func address()->sockaddr_un {
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of:&address.sun_path){ buffer in
            buffer.initializeMemory(as:UInt8.self,repeating:0)
            let bytes=Array(path.utf8)+[0];buffer.copyBytes(from:bytes)
        }
        address.sun_len=UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
    static func configure(_ fd:Int32,timeoutSeconds:Int=30){var tv=timeval(tv_sec:max(1,min(30,timeoutSeconds)),tv_usec:0);setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,socklen_t(MemoryLayout<timeval>.size));setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&tv,socklen_t(MemoryLayout<timeval>.size));var yes:Int32=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout<Int32>.size))}
    static func readExactly(_ fd:Int32,_ length:Int)throws->Data {
        guard length>=0,length<=maximum else{throw ChengluError.message("本机消息长度不正确。")}
        var data=Data(count:length);var offset=0
        while offset<length {let n=data.withUnsafeMutableBytes{raw in Darwin.read(fd,raw.baseAddress!.advanced(by:offset),length-offset)};if n<0 && errno == EINTR{continue};guard n>0 else{throw ChengluError.message("防护后台未返回完整响应。")};offset+=n}
        return data
    }
    static func readMessage(_ fd:Int32)throws->[String:Any] {
        let header=try readExactly(fd,4);let size=header.reduce(UInt32(0)){($0<<8)|UInt32($1)}
        guard size>0,size<=maximum,let object=try JSONSerialization.jsonObject(with:readExactly(fd,Int(size))) as? [String:Any] else {throw ChengluError.message("本机消息格式不正确。")};return object
    }
    static func writeMessage(_ fd:Int32,_ value:[String:Any])throws {
        let data=try JSONSerialization.data(withJSONObject:value,options:[.withoutEscapingSlashes]);guard data.count<=maximum else{throw ChengluError.message("本机消息过大。")}
        let n=UInt32(data.count);var frame=Data([UInt8((n>>24)&255),UInt8((n>>16)&255),UInt8((n>>8)&255),UInt8(n&255)]);frame.append(data)
        var offset=0
        while offset<frame.count {let count=frame.withUnsafeBytes{Darwin.write(fd,$0.baseAddress!.advanced(by:offset),frame.count-offset)};if count<0 && errno==EINTR{continue};guard count>0 else{throw ChengluError.message("无法发送本机请求。")};offset+=count}
    }
    static func request(_ value:[String:Any],timeoutSeconds:Int=30)throws->[String:Any] {
        let fd=socket(AF_UNIX,SOCK_STREAM,0);guard fd>=0 else{throw ChengluError.message("无法创建本机连接。")};defer{close(fd)};configure(fd,timeoutSeconds:timeoutSeconds)
        var addr=address()
        let result=withUnsafePointer(to:&addr){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        guard result==0 else{throw ChengluError.message("系统防护服务未安装或尚未启动。")}
        try writeMessage(fd,value);let reply=try readMessage(fd)
        guard reply["ok"] as? Bool == true else{throw ChengluError.message(reply["error"] as? String ?? "系统防护请求失败。")}
        return reply["data"] as? [String:Any] ?? [:]
    }
}
