import Foundation
import Darwin

/// A bounded DNS exchange pinned to an interface, not just a source address.
/// Source binding alone does not prevent the routing table selecting a TUN.
enum BoundDNSProbe {
    struct Result {
        var attempted=false
        var responded=false
        var error:Int32=0
    }
    static func packet(_ id:UInt16)->[UInt8] {
        [UInt8(id >> 8),UInt8(id & 255),1,0,0,1,0,0,0,0,0,0,7]+Array("example".utf8)+[3]+Array("com".utf8)+[0,0,1,0,1]
    }
    static func validResponse(_ bytes:[UInt8],id:UInt16)->Bool {
        // Even REFUSED or SERVFAIL proves an external exchange; it is not blocked.
        bytes.count>=12 && bytes[0]==UInt8(id >> 8) && bytes[1]==UInt8(id & 255) && bytes[2]&0x80 != 0 && bytes[2]&0x78 == 0
    }
    static func run(interface:String,tcp:Bool,server:String="1.1.1.1",port:UInt16=53,timeout:Double=3)->Result {
        var result=Result(),index=if_nametoindex(interface)
        guard index>0,timeout>0,timeout<=5 else{result.error=EINVAL;return result}
        let fd=socket(AF_INET,tcp ? SOCK_STREAM:SOCK_DGRAM,0)
        guard fd>=0 else{result.error=errno;return result};defer{close(fd)}
        var yes:Int32=1
        guard setsockopt(fd,IPPROTO_IP,IP_BOUND_IF,&index,socklen_t(MemoryLayout.size(ofValue:index)))==0,
              setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))==0,
              fcntl(fd,F_SETFL,O_NONBLOCK)==0 else{result.error=errno;return result}
        var actual:UInt32=0,size=socklen_t(MemoryLayout<UInt32>.size)
        guard getsockopt(fd,IPPROTO_IP,IP_BOUND_IF,&actual,&size)==0,actual==index else{result.error=EINVAL;return result}
        var destination=sockaddr_in();destination.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);destination.sin_family=sa_family_t(AF_INET);destination.sin_port=port.bigEndian
        guard server.withCString({inet_pton(AF_INET,$0,&destination.sin_addr)})==1 else{result.error=EINVAL;return result}
        let deadline=DispatchTime.now().uptimeNanoseconds+UInt64(timeout*1_000_000_000)
        func ready(_ events:Int16)->Bool {
            while true {
                let now=DispatchTime.now().uptimeNanoseconds
                guard now<deadline else{return false}
                let left=deadline-now
                var descriptor=pollfd(fd:fd,events:events,revents:0)
                let count=poll(&descriptor,1,Int32(min(left/1_000_000+1,5000)))
                if count>0{return descriptor.revents & (events|Int16(POLLERR)|Int16(POLLHUP)) != 0}
                if count<0 && errno != EINTR{return false}
            }
        }
        result.attempted=true
        let connected=withUnsafePointer(to:&destination){$0.withMemoryRebound(to:sockaddr.self,capacity:1){connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        if connected != 0 {
            guard errno==EINPROGRESS,ready(Int16(POLLOUT)) else{result.error=ETIMEDOUT;return result}
            var failure:Int32=0,length=socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd,SOL_SOCKET,SO_ERROR,&failure,&length)==0,failure==0 else{result.error=failure==0 ? errno:failure;return result}
        }
        let id=UInt16.random(in:0...UInt16.max),query=packet(id)
        let bytes=tcp ? [UInt8(query.count >> 8),UInt8(query.count & 255)]+query:query
        var sent=0
        while sent<bytes.count {
            guard ready(Int16(POLLOUT)) else{result.error=ETIMEDOUT;return result}
            let n=bytes.withUnsafeBytes{send(fd,$0.baseAddress!.advanced(by:sent),bytes.count-sent,0)}
            if n<0 && (errno==EINTR || errno==EAGAIN){continue}
            guard n>0,tcp || n==bytes.count else{result.error=errno;return result};sent+=n
        }
        var response=[UInt8](),expected:Int?
        while ready(Int16(POLLIN)) {
            var chunk=[UInt8](repeating:0,count:4096)
            let n=recv(fd,&chunk,chunk.count,0)
            if n<0 && (errno==EINTR || errno==EAGAIN){continue}
            guard n>0 else{result.error=n==0 ? ECONNRESET:errno;return result}
            response+=chunk.prefix(n)
            if !tcp {result.responded=validResponse(response,id:id);result.error=result.responded ? 0:EPROTO;return result}
            if response.count>=2,expected==nil{expected=Int(response[0])*256+Int(response[1]);if expected!<12 || expected!>4096{result.error=EPROTO;return result}}
            if let expected,response.count>=expected+2{result.responded=validResponse(Array(response[2..<expected+2]),id:id);result.error=result.responded ? 0:EPROTO;return result}
        }
        result.error=ETIMEDOUT;return result
    }
}
