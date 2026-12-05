import Foundation

let path=CommandLine.arguments[1]
let raw=try Data(contentsOf:URL(fileURLWithPath:path))
let f=try JSONSerialization.jsonObject(with:raw) as! [String:Any]
let key=f["publicKeyPEM"] as! String,device=f["deviceID"] as! String,nonce=f["nonce"] as! String
let folder=URL(fileURLWithPath:path).deletingLastPathComponent()
guard try WebsiteAuthority.read(folder).publicKeyPEM==key else{fatalError("authority pin mismatch")}
let authorityFile=folder.appendingPathComponent("website-authority.json")
try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:authorityFile.path)
var rejectedPublicFile=false
do{_ = try WebsiteAuthority.read(folder)}catch{rejectedPublicFile=true}
try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:authorityFile.path)
guard rejectedPublicFile else{fatalError("non-private authority file accepted")}
let originalAuthority=try Data(contentsOf:authorityFile)
let linkedAuthority=folder.appendingPathComponent("authority-link-source.json")
try originalAuthority.write(to:linkedAuthority);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:linkedAuthority.path)
func mustRejectAuthority(_ name:String){do{_ = try WebsiteAuthority.read(folder);fatalError("accepted invalid authority: \(name)")}catch{}}
try FileManager.default.removeItem(at:authorityFile)
try FileManager.default.createSymbolicLink(at:authorityFile,withDestinationURL:linkedAuthority)
mustRejectAuthority("symbolic link")
try FileManager.default.removeItem(at:authorityFile)
try FileManager.default.linkItem(at:linkedAuthority,to:authorityFile)
mustRejectAuthority("hard link")
try FileManager.default.removeItem(at:authorityFile)
try FileManager.default.createDirectory(at:authorityFile,withIntermediateDirectories:false)
mustRejectAuthority("directory")
try FileManager.default.removeItem(at:authorityFile)
try Data(repeating:32,count:8193).write(to:authorityFile);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:authorityFile.path)
mustRejectAuthority("oversized file")
try originalAuthority.write(to:authorityFile);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:authorityFile.path)
try FileManager.default.removeItem(at:linkedAuthority)
guard try WebsiteAuthority.read(folder).publicKeyPEM==key else{fatalError("restored authority mismatch")}
func envelope(_ name:String)throws->SignedEnvelope {try JSONDecoder().decode(SignedEnvelope.self,from:JSONSerialization.data(withJSONObject:f[name]!))}
let config=try ManagedConfig.verify(envelope("config"),publicKeyPEM:key,deviceID:device,minimumRevision:1)
guard config.deviceID==device else{fatalError("device mismatch")}
_ = try PreparationBusiness.verify(envelope("preparation"),keyPEM:key,deviceID:device,nonce:nonce)
_ = try BusinessNotificationFeed.verify(envelope("notifications"),keyPEM:key,deviceID:device,nonce:nonce,after:nil)
var rejected=false
do {_ = try ManagedConfig.verify(envelope("config"),publicKeyPEM:key,deviceID:UUID().uuidString,minimumRevision:1)}catch{rejected=true}
guard rejected else{fatalError("cross-device accepted")}
print("PASS: website signatures, config, preparation, notifications, cross-device rejection")
