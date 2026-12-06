import Foundation
import Darwin
var checks=0
func check(_ name:String,_ ok:Bool){precondition(ok,name);checks+=1;print("PASS "+name)}
func fixture(tcp:Bool,wrongID:Bool=false,respond:Bool=true)->UInt16 {
 let fd=socket(AF_INET,tcp ? SOCK_STREAM:SOCK_DGRAM,0);precondition(fd>=0)
 var a=sockaddr_in();a.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);a.sin_family=sa_family_t(AF_INET);a.sin_addr.s_addr=inet_addr("127.0.0.1")
 precondition(withUnsafePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}==0)
 var size=socklen_t(MemoryLayout<sockaddr_in>.size)
 precondition(withUnsafeMutablePointer(to:&a){$0.withMemoryRebound(to:sockaddr.self,capacity:1){getsockname(fd,$0,&size)}}==0)
 if tcp{precondition(listen(fd,1)==0)}
 DispatchQueue.global().async {
  defer{close(fd)}
  let client=tcp ? accept(fd,nil,nil):fd;guard client>=0 else{return};defer{if tcp{close(client)}}
  var buffer=[UInt8](repeating:0,count:512),peer=sockaddr_storage(),length=socklen_t(MemoryLayout<sockaddr_storage>.size)
  let n=withUnsafeMutablePointer(to:&peer){$0.withMemoryRebound(to:sockaddr.self,capacity:1){recvfrom(client,&buffer,buffer.count,0,$0,&length)}}
  guard n>14,respond else{Thread.sleep(forTimeInterval:0.4);return}
  var reply=Array(buffer.prefix(n));let offset=tcp ? 2:0;reply[offset+2] |= 0x80;reply[offset+3]=5
  if wrongID{reply[offset] ^= 1}
  if tcp {
   // Deliberately fragment the two-byte length header and DNS payload.
   _=reply.withUnsafeBytes{send(client,$0.baseAddress!,1,0)}
   Thread.sleep(forTimeInterval:0.02)
   _=reply.withUnsafeBytes{send(client,$0.baseAddress!.advanced(by:1),reply.count-1,0)}
  }else{_=withUnsafePointer(to:&peer){p in p.withMemoryRebound(to:sockaddr.self,capacity:1){sendto(client,reply,reply.count,0,$0,length)}}}
 }
 return UInt16(bigEndian:a.sin_port)
}
let invalid=BoundDNSProbe.run(interface:"no_such_interface",tcp:false)
check("missing interface never sends a probe",!invalid.attempted && !invalid.responded)
let id:UInt16=0x1234,q=BoundDNSProbe.packet(id)
check("request is not accepted as a response",!BoundDNSProbe.validResponse(q,id:id))
check("truncated response rejected",!BoundDNSProbe.validResponse(Array(q.prefix(4)),id:id))
for tcp in [false,true] {
 let port=fixture(tcp:tcp),r=BoundDNSProbe.run(interface:"lo0",tcp:tcp,server:"127.0.0.1",port:port,timeout:1)
 check("interface-bound \(tcp ? "TCP":"UDP") REFUSED proves network exchange",r.attempted && r.responded && r.error==0)
}
let mismatch=BoundDNSProbe.run(interface:"lo0",tcp:false,server:"127.0.0.1",port:fixture(tcp:false,wrongID:true),timeout:1)
check("unrelated DNS transaction rejected",mismatch.attempted && !mismatch.responded && mismatch.error==EPROTO)
let start=Date(),timeout=BoundDNSProbe.run(interface:"lo0",tcp:false,server:"127.0.0.1",port:fixture(tcp:false,respond:false),timeout:0.15)
check("no response terminates within deadline",timeout.attempted && !timeout.responded && Date().timeIntervalSince(start)<0.8)
print("\(checks) physical-interface DNS probe checks passed; loopback-only fixtures")
