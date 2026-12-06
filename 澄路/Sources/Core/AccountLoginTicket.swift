import Foundation

/// The website uses seconds/snake_case; the local test service uses
/// milliseconds/camelCase. Both represent the same short, account-bound grant.
struct AccountLoginTicket {
    let ticket:String
    let expiresAt:Date
    init?(payload:[String:Any],accountID:String,now:Date=Date()) {
        guard let ticket=payload["ticket"] as? String,AccountLoginPolicy.capability(ticket) else{return nil}
        let localID=payload["accountId"] as? String,websiteID=payload["account_id"] as? String
        guard localID != nil || websiteID != nil,
              localID.map({$0==accountID}) ?? true,websiteID.map({$0==accountID}) ?? true else{return nil}
        let milliseconds=payload["expiresAt"] as? Double,seconds=payload["expires_at"] as? Double
        guard milliseconds != nil || seconds != nil else{return nil}
        if let milliseconds,let seconds,(!milliseconds.isFinite || !seconds.isFinite || abs(milliseconds/1000-seconds)>0.001){return nil}
        let stamp=seconds ?? milliseconds!/1000
        guard stamp.isFinite,stamp>now.timeIntervalSince1970,stamp<=now.addingTimeInterval(65).timeIntervalSince1970 else{return nil}
        self.ticket=ticket;expiresAt=Date(timeIntervalSince1970:stamp)
    }
}
