import Foundation

enum ReputationRenewalPolicy {
    static let lifetime:TimeInterval=86400
    static let lead:TimeInterval=1800
    static func due(expiry:Date?,now:Date=Date())->Bool {expiry.map{$0.timeIntervalSince(now)<=lead} ?? false}
    static func mustBlock(expected:String,observed:String?,verdict:String?)->Bool {
        observed.map{$0 != expected} == true || verdict=="excluded"
    }
}
struct ReputationBinding:Codable {
    let business:BusinessBinding
    let report:NodeScreeningReport
    var receipt:SignedEnvelope
    func verified(ip:String)throws->NodeReputationReceipt {
        try business.validate()
        return try NodeReputationReceipt.verify(receipt,keyPEM:business.publicKeyPEM,deviceID:business.deviceID,report:report,ip:ip)
    }
}
