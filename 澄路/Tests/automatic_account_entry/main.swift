import Foundation

@main struct AutomaticAccountEntryTest {
 @MainActor static func main() async throws {
  var launched=[String](),legacyOpened=false,requests=[String]()
  let model=WebsiteAccountsModel(dependencies:.init(start:{},request:{path,_ in
   requests.append(path)
   return ["accounts":[["id":"fixture-account","label":"Claude Free","email":"owned@example.test","tier":"Free","state":"assigned","hasInvite":false,"loginMode":"gmail_automatic"]]]
  },status:{GuardStatus()},open:{_ in legacyOpened=true;return true},copy:{_ in},webURLAllowed:{_ in false},automaticLogin:{id in
   launched.append(id);try await Task.sleep(nanoseconds:10_000_000)
  }))
  await model.load();precondition(model.accounts.count==1&&model.accounts[0].available)
  model.launch("fixture-account");model.launch("fixture-account")
  try await Task.sleep(nanoseconds:30_000_000)
  precondition(launched==["fixture-account"]);precondition(!legacyOpened);precondition(requests==["/device/ai-accounts"]);precondition(!model.loading)
  model.launch("other-account");precondition(launched.count==1)
  let unsupported=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in ["accounts":[["id":"fixture","label":"Free","email":"owned@example.test","tier":"Free","state":"assigned","hasInvite":false,"loginMode":"gmail_automatic"]]]},status:{GuardStatus()},open:{_ in false},copy:{_ in},webURLAllowed:{_ in false}))
  await unsupported.load();unsupported.launch("fixture");precondition(!unsupported.issue.isEmpty)
  print("PASS automatic account dispatch, double-click guard, account ownership selection, no legacy browser fallback, and unavailable-component message")
  var desktopCalls=0,webCalls=0,installed=true,desktopFails=false
  var held:CheckedContinuation<Bool,Error>?
  var hold=false
  let desktop=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in
   ["accounts":[["id":"fixture","label":"Free","email":"owned@example.test","tier":"Free","state":"assigned","hasInvite":false,"loginMode":"gmail_automatic"]]]
  },status:{GuardStatus()},open:{_ in fatalError("legacy browser must not open")},copy:{_ in fatalError("no clipboard")},webURLAllowed:{_ in false},automaticLogin:{_ in webCalls+=1;try await Task.sleep(nanoseconds:10_000_000)},desktopOpen:{_ in
   desktopCalls+=1
   if hold{return try await withCheckedThrowingContinuation{held=$0}}
   if desktopFails{throw ChengluError.message("桌面端启动失败")}
   return installed
  }))
  await desktop.load();desktop.launch("fixture");desktop.launch("fixture")
  try await Task.sleep(nanoseconds:30_000_000)
  precondition(desktopCalls==1 && webCalls==0 && !desktop.loading && desktop.progress.message.contains("保留原有登录"))
  precondition(!desktop.progress.message.contains("登录成功"))
  desktop.launch("fixture",preferDesktop:false);try await Task.sleep(nanoseconds:30_000_000)
  precondition(desktopCalls==1 && webCalls==1)
  installed=false;desktop.launch("fixture");try await Task.sleep(nanoseconds:30_000_000)
  precondition(desktopCalls==2 && webCalls==2 && !desktop.loading)
  desktopFails=true;desktop.launch("fixture");try await Task.sleep(nanoseconds:30_000_000)
  precondition(webCalls==2 && desktop.issue=="桌面端启动失败")
  hold=true;desktopFails=false;desktop.launch("fixture");try await Task.sleep(nanoseconds:5_000_000)
  desktop.cancelLaunch();held?.resume(returning:false);held=nil
  try await Task.sleep(nanoseconds:10_000_000)
  precondition(webCalls==2 && desktop.progress.message=="已取消打开 Claude。" && !desktop.loading)
  print("PASS desktop-first, no redundant email, explicit web fallback, launch failure, cancellation and honest status")
  var nativeCalls=0,nativeComplete=false
  var nativeWait:CheckedContinuation<Void,Never>?
  let coordinated=WebsiteAccountsModel(dependencies:.init(start:{},request:{_,_ in
   ["accounts":[["id":"fixture","label":"Free","email":"owned@example.test","tier":"Free","state":"assigned","hasInvite":false,"loginMode":"gmail_automatic"]]]
  },status:{GuardStatus()},open:{_ in fatalError("no external browser")},copy:{_ in fatalError("no clipboard")},webURLAllowed:{_ in false},automaticLogin:{_ in webCalls+=1},desktopOpen:{_ in fatalError("opener is not authentication")},desktopLogin:{_ in
   nativeCalls+=1;await withCheckedContinuation{nativeWait=$0};nativeComplete=true
  }))
  await coordinated.load();coordinated.launch("fixture");coordinated.launch("fixture")
  try await Task.sleep(nanoseconds:10_000_000)
  precondition(nativeCalls==1 && coordinated.loading && !nativeComplete && !coordinated.progress.message.contains("已确认"))
  nativeWait?.resume();try await Task.sleep(nanoseconds:10_000_000)
  precondition(!coordinated.loading && nativeComplete && coordinated.progress.message.contains("已确认所选账号"))
  coordinated.launch("fixture",preferDesktop:false);try await Task.sleep(nanoseconds:10_000_000)
  precondition(nativeCalls==1 && webCalls==3)
  print("PASS primary compact coordinator waits for verified desktop completion; web remains explicit")
  func protected()->GuardStatus {var s=GuardStatus();s.owner=getuid();s.phase="protected";s.mode="protected";s.firewallLoaded=true;s.dnsApplied=true;s.ipv6Blocked=true;s.networkConflicts=[];s.checkedAt=Date();s.networkConflictCheckedAt=Date();return s}
  let assigned=try JSONDecoder().decode(ClaudeAccountList.self,from:JSONSerialization.data(withJSONObject:["accounts":[["id":"fixture","label":"Free","email":"owned@example.test","tier":"Free","state":"assigned","hasInvite":false,"loginMode":"gmail_automatic"]]])).accounts
  var live=protected(),openCount=0
  let ok=try await ClaudeDesktopEntry.open(accountID:"fixture",uid:getuid(),status:{live},accounts:{assigned},launch:{openCount+=1;return true})
  precondition(ok && openCount==1)
  do{_ = try await ClaudeDesktopEntry.open(accountID:"fixture",uid:getuid(),status:{live},accounts:{[]},launch:{openCount+=1;return true});fatalError("revoked account opened")}catch{}
  do{_ = try await ClaudeDesktopEntry.open(accountID:"fixture",uid:getuid(),status:{live},accounts:{live.generation=UUID().uuidString;return assigned},launch:{openCount+=1;return true});fatalError("changed protection opened")}catch{}
  live.phase="paused"
  do{_ = try await ClaudeDesktopEntry.open(accountID:"fixture",uid:getuid(),status:{live},accounts:{assigned},launch:{openCount+=1;return true});fatalError("paused protection opened")}catch{}
  precondition(openCount==1)
  print("PASS desktop entry rechecks entitlement and protection generation before launch")
 }
}
