import Foundation

enum ClaudeLaunchPolicy {
    static func allowsMagicLink(_ url:URL)->Bool {
        let raw=url.absoluteString
        guard raw.utf8.count<=4096,raw.hasPrefix("https://claude.ai/"),let decoded=raw.removingPercentEncoding,!decoded.contains("\\"),decoded.rangeOfCharacter(from:.controlCharacters.union(.whitespacesAndNewlines))==nil,url.scheme=="https",url.host=="claude.ai",url.port==nil,url.user==nil,url.password==nil else{return false}
        let path=url.path
        guard !path.split(separator:"/",omittingEmptySubsequences:false).contains(where:{$0=="." || $0==".."}) else{return false}
        return ["/magic-link","/join"].contains(where:{path==$0 || path.hasPrefix($0+"/")})
    }
    static func allows(_ url:URL)->Bool {
        if url.absoluteString=="claude://claude.ai/new"{return true}
        return url.scheme=="https" && url.host=="claude.ai" && url.port==nil && url.user==nil && url.password==nil && url.absoluteString.utf8.count<=8192
    }
}
