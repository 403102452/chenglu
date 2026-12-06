import Foundation

/// A short-lived continuation contains only the account identifier, never mail
/// codes or credentials. The normal account/protection gates run again.
struct DesktopLoginResume:Codable {
    let accountID:String
    var createdAt=Date()
    func valid(now:Date=Date())->Bool {
        let age=now.timeIntervalSince(createdAt)
        return age>=0 && age<=600 && accountID.range(of:"^[A-Za-z0-9-]{1,100}$",options:.regularExpression) != nil
    }
}
