import Foundation

struct BusinessBinding:Codable {
    let deviceID:String
    let deviceToken:String
    let publicKeyPEM:String
    let exitID:String
    var revision:Int
    var expiresAt:Date?
    var licenseID:String?=nil
    var approvedNodeDigests:[String]?=nil
    var screenedIPv4:String?=nil
    var managedTrusted:Bool?=nil
    var websiteOrigin:String?=nil
    func validate()throws {
        if let websiteOrigin{try WebsiteBootstrapRequest.validateContext(ScreeningManagement(origin:websiteOrigin,publicKeyPEM:publicKeyPEM,deviceID:deviceID,deviceToken:deviceToken))}
        guard UUID(uuidString:deviceID) != nil,deviceToken.count>=32,deviceToken.count<=200,publicKeyPEM.count<=2000,!exitID.isEmpty,exitID.count<=100,revision>=0 else{throw ChengluError.message("设备授权绑定参数不正确。")}
    }
}
