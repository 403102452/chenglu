import Foundation

/// Tickets are carried only in fragments on the fixed handoff pages. They never
/// become query parameters, diagnostics, or a redirect supplied by the server.
enum CustomerCenterURLPolicy {
    static func ticket(_ raw:String,expiresAt:Double,now:Date=Date())->URL? {
        guard raw.utf8.count<=4096,
              !raw.unicodeScalars.contains(where:{CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)}),
              let parts=URLComponents(string:raw),let url=parts.url,
              ["https","http"].contains(parts.scheme ?? ""),parts.host?.isEmpty==false,
              parts.user==nil,parts.password==nil,parts.percentEncodedQuery==nil,
              ["/client-login.html","/device-login.html"].contains(parts.percentEncodedPath),
              let fragment=parts.percentEncodedFragment,
              fragment.range(of:"^ticket=[A-Za-z0-9_-]{43}$",options:.regularExpression) != nil,
              expiresAt.isFinite,expiresAt>now.timeIntervalSince1970*1000,
              expiresAt<=now.addingTimeInterval(65).timeIntervalSince1970*1000 else{return nil}
        return url
    }

    /// The caller obtains this URL from installed authority configuration, never
    /// from an API response. Allow only the customer page or local sandbox root.
    static func manual(_ url:URL)->Bool {
        guard let parts=URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.host?.isEmpty==false,parts.user==nil,parts.password==nil,parts.fragment==nil,
              parts.scheme=="https" || (parts.scheme=="http" && parts.host=="127.0.0.1") else{return false}
        if parts.percentEncodedPath=="/account.html" {return parts.percentEncodedQuery=="view=orders"}
        return parts.scheme=="http" && parts.host=="127.0.0.1" && parts.port==19443 &&
               ["","/"].contains(parts.percentEncodedPath) && parts.percentEncodedQuery==nil
    }
}
