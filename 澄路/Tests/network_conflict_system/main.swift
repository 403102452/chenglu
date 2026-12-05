import Foundation
let reasons=try NetworkSystem.networkConflicts()
let result:[String:Any]=["readOnly":true,"conflicts":reasons,"networkChanged":false,"scope":"OS proxy settings, active VPN list, routing tables, process names"]
print(String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys,.prettyPrinted]),as:UTF8.self))
