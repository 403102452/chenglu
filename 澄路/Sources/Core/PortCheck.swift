import Foundation
import Darwin

enum PortCheck {
    /// Keep the requested port when possible; otherwise ask the OS for a free
    /// loopback port. Never signal the process that owns an occupied port.
    static func availablePair(mixed:Int,controller:Int)throws->(Int,Int) {
        func choose(_ preferred:Int,excluding:Int?)throws->Int {
            if preferred != excluding,(try? requireAvailable(preferred)) != nil{return preferred}
            for _ in 0..<12 {
                let fd=Darwin.socket(AF_INET,SOCK_STREAM,0)
                guard fd>=0 else{throw ChengluError.message("无法分配本地连接端口。")}
                var a=sockaddr_in();a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=sa_family_t(AF_INET);a.sin_addr.s_addr=inet_addr("127.0.0.1")
                let bound=withUnsafePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
                var size=socklen_t(MemoryLayout<sockaddr_in>.size)
                let read=withUnsafeMutablePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.getsockname(fd,$0,&size)}}
                Darwin.close(fd)
                let port=Int(UInt16(bigEndian:a.sin_port))
                if bound==0,read==0,port != excluding,(1024...65535).contains(port){return port}
            }
            throw ChengluError.message("未能分配可用端口，请稍后重试。其他应用保持不变。")
        }
        let first=try choose(mixed,excluding:nil)
        return (first,try choose(controller,excluding:first))
    }
    static func requireAvailable(_ port: Int, allowPrivileged: Bool = false, alsoUDP: Bool = false) throws {
        guard ((allowPrivileged ? 1 : 1024)...65535).contains(port) else { throw ChengluError.message("本地端口不合法。") }
        if alsoUDP { try requireAvailableUDP(port) }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ChengluError.message("无法检查本地网络端口。") }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { throw ChengluError.message("本地端口 \(port) 已被占用，请在设置中更换端口。") }
    }
    private static func requireAvailableUDP(_ port:Int)throws {
        let fd=Darwin.socket(AF_INET,SOCK_DGRAM,0);guard fd>=0 else{throw ChengluError.message("无法检查UDP端口。")};defer{Darwin.close(fd)}
        var a=sockaddr_in();a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=sa_family_t(AF_INET);a.sin_port=UInt16(port).bigEndian;inet_pton(AF_INET,"127.0.0.1",&a.sin_addr)
        let code=withUnsafePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        guard code==0 else{throw ChengluError.message("UDP端口\(port)已被占用。")}
    }
}
