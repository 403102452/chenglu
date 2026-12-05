import Foundation
import CoreFoundation

/// A deliberately narrow bootstrap resolver. It never accepts a URL supplied by
/// the client, follows redirects, uses a system proxy, or disables TLS checks.
enum BootstrapResolverPolicy {
    static let address="1.1.1.1"
    static func hostname(_ value:String)->Bool {
        guard !value.isEmpty,value.utf8.count<=253 else{return false}
        return value.split(separator:".",omittingEmptySubsequences:false).allSatisfy { label in
            let s=String(label)
            return !s.isEmpty && s.utf8.count<=63 && s.range(of:#"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$"#,options:.regularExpression) != nil
        }
    }
    static func arguments(host:String,interface:String)throws->[String] {
        guard hostname(host),interface.range(of:#"^(en|bridge)[0-9]+$"#,options:.regularExpression) != nil else{throw ChengluError.message("启动解析的域名或物理接口无效。")}
        var url=URLComponents(string:"https://cloudflare-dns.com/dns-query")!
        url.queryItems=[URLQueryItem(name:"name",value:host),URLQueryItem(name:"type",value:"A"),URLQueryItem(name:"cd",value:"false")]
        return ["-q","-4","--silent","--show-error","--fail","--max-time","4","--connect-timeout","3","--max-filesize","65536","--proto","=https","--noproxy","*","--proxy","","--interface",interface,"--resolve","cloudflare-dns.com:443:"+address,"--header","accept: application/dns-json",url.url!.absoluteString]
    }
    static func addresses(_ data:Data,host:String)throws->[String] {
        func number(_ value:Any?)->Int? {guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite,n.doubleValue.rounded()==n.doubleValue,abs(n.doubleValue)<Double(Int.max) else{return nil};return n.intValue}
        func name(_ raw:Any?)->String? {guard var value=raw as? String else{return nil};if value.hasSuffix("."){value.removeLast()};return hostname(value) ? value.lowercased() : nil}
        guard hostname(host),data.count<=65536,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],number(object["Status"])==0,object["TC"] as? Bool==false,let questions=object["Question"] as? [[String:Any]],questions.count==1,name(questions[0]["name"])==host.lowercased(),number(questions[0]["type"])==1,let answers=object["Answer"] as? [[String:Any]],answers.count<=128 else{throw ChengluError.message("启动解析未取得匹配的完整DNS响应，继续保持阻断。")}
        var current=host.lowercased(),visited=Set<String>()
        for _ in 0..<8 {
            guard visited.insert(current).inserted else{throw ChengluError.message("启动解析出现别名循环。")}
            let rows=answers.filter{name($0["name"])==current}
            let records=rows.filter{number($0["type"])==1}
            if !records.isEmpty {
                var ips=Set<String>()
                for row in records {guard let ip=row["data"] as? String,IPv4.isAddress(ip),let ttl=number(row["TTL"]),ttl>=0,ttl<=Int(Int32.max) else{throw ChengluError.message("启动解析返回了无效IPv4记录。")};ips.insert(ip)}
                return ips.sorted()
            }
            let aliases=rows.filter{number($0["type"])==5}
            guard aliases.count==1,let target=name(aliases[0]["data"]) else{throw ChengluError.message("节点未取得IPv4地址，继续保持阻断。")};current=target
        }
        throw ChengluError.message("启动解析别名链过长。")
    }
}
