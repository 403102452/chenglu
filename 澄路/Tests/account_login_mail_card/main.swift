import AppKit
import Foundation

func check(_ ok:Bool,_ label:String){if !ok{fatalError(label)}}
let app=NSApplication.shared
app.setActivationPolicy(.prohibited)
@MainActor func run() throws {
let window=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:220),styleMask:[.titled],backing:.buffered,defer:false)
let card=AccountLoginMailCard();let root=NSView(frame:NSRect(x:0,y:0,width:900,height:220));window.contentView=root
card.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(card)
NSLayoutConstraint.activate([card.leadingAnchor.constraint(equalTo:root.leadingAnchor),card.trailingAnchor.constraint(equalTo:root.trailingAnchor),card.topAnchor.constraint(equalTo:root.topAnchor)])
let expiry=Date().addingTimeInterval(50)
let mail=AccountLoginMail(payload:["email":"owned@example.test","login_url":"https://claude.ai/magic-link#SYNTHETIC","display_until":expiry.timeIntervalSince1970],email:"owned@example.test",leaseExpiry:expiry)!
card.render(email:"owned@example.test",status:"已收到登录邮件",detail:"点击继续登录，将在下方原登录窗口完成验证，无需打开 Gmail。",mail:mail,canRefresh:true)
check(!card.continueButton.isHidden && card.continueButton.isEnabled,"link action available")
var clicked=0;card.onContinue={clicked+=1};card.continueButton.performClick(nil);check(clicked==1,"native continue action")
card.render(email:"owned@example.test",status:"正在验证",detail:"正在处理…",mail:mail,canRefresh:true,busy:true)
check(!card.continueButton.isEnabled && !card.refreshButton.isEnabled,"busy blocks duplicate actions")
card.render(email:"owned@example.test",status:"已收到登录邮件",detail:"点击继续登录，将在下方原登录窗口完成验证，无需打开 Gmail。",mail:mail,canRefresh:true)
root.layoutSubtreeIfNeeded()
check(card.frame.height>100 && card.frame.height<=220,"card fits window")
let output=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
if let image=card.bitmapImageRepForCachingDisplay(in:card.bounds){card.cacheDisplay(in:card.bounds,to:image);try image.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("邮件验证卡片.png"))}
card.render(email:"",status:"登录尚未完成",detail:"授权已失效，请返回我的账号重新登录。")
check(card.continueButton.isHidden && card.refreshButton.isHidden && card.account.stringValue.isEmpty,"ended state clears actions and identity")
check(!card.detail.stringValue.contains("SYNTHETIC"),"raw link never displayed")
card.render(email:"owned@example.test",status:"正在等待登录邮件",detail:"可检查新邮件或查看官方页面。",canRefresh:true,remaining:45,canReload:true)
check(!card.refreshButton.isHidden && !card.reloadButton.isHidden && !card.closeButton.isHidden,"waiting offers recovery and exit")
check(card.countdown.stringValue.contains("45"),"visible bounded countdown")
var reloads=0,closes=0;card.onReload={reloads+=1};card.onClose={closes+=1}
card.reloadButton.performClick(nil);card.closeButton.performClick(nil)
check(reloads==1 && closes==1,"native retry and return actions")
print("Native mail card: 9 UI checks passed; synthetic data only")
}
Task { @MainActor in
    do{try run();exit(0)}catch{print("Mail card fixture failed: \(type(of:error))");exit(1)}
}
app.run()
