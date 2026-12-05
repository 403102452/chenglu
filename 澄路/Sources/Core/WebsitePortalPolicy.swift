import Foundation

/// The website owns customer accounts; the local sandbox does not grant them.
enum WebsitePortalPolicy {
    static let developmentOrigin = "http://127.0.0.1:4178"
    static func origin(_ raw:String)->URL? {
        guard let c=URLComponents(string:raw.trimmingCharacters(in:.whitespacesAndNewlines)),c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,c.path.isEmpty || c.path=="/" else{return nil}
        let local=c.scheme=="http" && ["127.0.0.1","localhost"].contains(c.host ?? "") && c.port==4178
        let production=c.scheme=="https" && c.host=="ai.mekkz.com" && (c.port==nil || c.port==443)
        guard local || production else{return nil}
        var value=c;value.path="";return value.url
    }
    static func internalURL(_ url:URL,origin:URL)->Bool {
        url.scheme==origin.scheme && url.host==origin.host && url.port==origin.port && url.user==nil && url.password==nil
    }
    static func officialLogin(_ url:URL)->Bool {
        guard url.scheme=="https",url.user==nil,url.password==nil,url.port==nil || url.port==443 else{return false}
        return ["claude.ai","chatgpt.com","accounts.google.com","muse.ai"].contains(url.host ?? "")
    }
    static func accountsURL(_ origin:URL)->URL {
        var c=URLComponents(url:origin,resolvingAgainstBaseURL:false)!
        c.path="/account.html";c.queryItems=[URLQueryItem(name:"view",value:"accounts")];return c.url!
    }
}
