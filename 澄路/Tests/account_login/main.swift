import Foundation
func check(_ condition:Bool,_ name:String){if !condition{fatalError(name)}}
check(AccountLoginPolicy.accountID("A0123456789abcdef"),"account ID")
check(!AccountLoginPolicy.accountID("A0123456789abcdef';fetch()"),"injected ID")
check(AccountLoginPolicy.capability(String(repeating:"a",count:43)),"capability")
check(!AccountLoginPolicy.capability("bad"),"short capability")
for value in ["http://claude.ai/login","https://claude.ai.evil.test/login","https://evil@claude.ai/login","https://claude.ai:444/login"] {check(!AccountLoginPolicy.navigation(URL(string:value)!),"navigation boundary")}
check(AccountLoginPolicy.mailLink(URL(string:"https://claude.ai/magic-link?token=synthetic")!),"mail link")
check(!AccountLoginPolicy.mailLink(URL(string:"https://claude.ai/settings?token=synthetic")!),"mail path boundary")
let script=AccountLoginPolicy.script(email:"owned\";throw new Error('injection');@example.test")
check(script.contains("\\\""),"escaped JS values")
print("AccountLoginPolicy: 9 boundary groups passed")
let now=Date()
let lease=now.addingTimeInterval(30)
let payload:[String:Any] = ["email":"owned@example.test","code":"123456","display_until":now.addingTimeInterval(300).timeIntervalSince1970]
let receipt=AccountLoginMail(payload:payload,email:"owned@example.test",now:now,leaseExpiry:lease)
check(receipt?.code=="123456" && receipt?.expiresAt==lease,"receipt limited by grant")
check(receipt?.isValid(at:lease)==false,"receipt expires at boundary")
check(AccountLoginMail(payload:payload,email:"other@example.test",now:now,leaseExpiry:lease)==nil,"wrong recipient blocked")
var broken=payload;broken["display_until"]=now.addingTimeInterval(-1).timeIntervalSince1970
check(AccountLoginMail(payload:broken,email:"owned@example.test",now:now,leaseExpiry:lease)==nil,"old receipt blocked")
broken=payload;broken["login_url"]="https://claude.ai/magic-link#synthetic"
check(AccountLoginMail(payload:broken,email:"owned@example.test",now:now,leaseExpiry:lease)==nil,"ambiguous receipt blocked")
broken.removeValue(forKey:"code");broken["login_url"]="https://evil.example/magic-link#synthetic"
check(AccountLoginMail(payload:broken,email:"owned@example.test",now:now,leaseExpiry:lease)==nil,"foreign link blocked")
broken["login_url"]="https://claude.ai/magic-link#synthetic"
check(AccountLoginMail(payload:broken,email:"owned@example.test",now:now,leaseExpiry:lease)?.link != nil,"official receipt accepted")
print("Mail card: 7 recipient, expiry and URL checks passed")
let challenge=URL(string:"https://newassets.hcaptcha.com/captcha/v1/static/hcaptcha.html#frame=challenge")!
check(AccountLoginPolicy.challengeFrame(challenge),"known challenge frame allowed")
check(!AccountLoginPolicy.navigation(challenge),"challenge cannot be top-level login destination")
check(!AccountLoginPolicy.challengeFrame(URL(string:"https://newassets.hcaptcha.com.evil.test/captcha/test")!),"challenge domain lookalike blocked")
print("Challenge frame: 3 scope checks passed")
check(AccountLoginPolicy.deadline(expiry:Double.nan,now:now)==nil,"non-finite expiry rejected")
check(AccountLoginPolicy.deadline(expiry:now.timeIntervalSince1970-1,now:now)==nil,"expired grant rejected")
check(AccountLoginPolicy.deadline(expiry:now.timeIntervalSince1970+9999,now:now)==now.addingTimeInterval(270),"login wait bounded independently")
print("Deadline: 3 timeout boundary checks passed")
