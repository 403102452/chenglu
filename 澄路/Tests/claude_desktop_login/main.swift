import AppKit

@main struct DesktopLoginTests {
    @MainActor static func main()async throws {
        setbuf(stdout,nil);NSApplication.shared.setActivationPolicy(.prohibited)
        var passed=0
        func check(_ ok:Bool,_ text:String){precondition(ok,text);passed+=1;print("PASS \(text)")}
        let official=URL(string:"https://claude.ai/new")!
        let ticketNow=Date(),capability=String(repeating:"a",count:43),accountID="A0123456789abcdef"
        let websiteTicket:[String:Any] = ["ticket":capability,"account_id":accountID,"expires_at":ticketNow.addingTimeInterval(60).timeIntervalSince1970]
        let localTicket:[String:Any] = ["ticket":capability,"accountId":accountID,"expiresAt":ticketNow.addingTimeInterval(60).timeIntervalSince1970*1000]
        check(AccountLoginTicket(payload:websiteTicket,accountID:accountID,now:ticketNow)?.ticket==capability,"website second-based grant accepted without a local mailbox")
        check(AccountLoginTicket(payload:localTicket,accountID:accountID,now:ticketNow)?.expiresAt==AccountLoginTicket(payload:websiteTicket,accountID:accountID,now:ticketNow)?.expiresAt,"local and remote ticket formats have identical expiry")
        var badTicket=websiteTicket;badTicket["account_id"]="other"
        check(AccountLoginTicket(payload:badTicket,accountID:accountID,now:ticketNow)==nil,"another account's grant rejected")
        badTicket=websiteTicket;badTicket["expires_at"]=ticketNow.addingTimeInterval(-1).timeIntervalSince1970
        check(AccountLoginTicket(payload:badTicket,accountID:accountID,now:ticketNow)==nil,"expired grant rejected")
        badTicket=websiteTicket;badTicket["expires_at"]=ticketNow.addingTimeInterval(3600).timeIntervalSince1970
        check(AccountLoginTicket(payload:badTicket,accountID:accountID,now:ticketNow)==nil,"unexpectedly long grant rejected")
        badTicket=websiteTicket;badTicket["expiresAt"]=ticketNow.addingTimeInterval(50).timeIntervalSince1970*1000
        check(AccountLoginTicket(payload:badTicket,accountID:accountID,now:ticketNow)==nil,"conflicting expiry formats rejected")
        check(ClaudeDesktopAccess.mailWaitingLabel("Check your inbox") && ClaudeDesktopAccess.mailWaitingLabel("点击发送至以下邮箱地址的链接"),"link-only login pages trigger backend mail retrieval")
        check(!ClaudeDesktopAccess.mailWaitingLabel("电子邮箱"),"email entry label is not mistaken for the mail waiting page")
        check(ClaudeDesktopAccess.signInLabels.contains("开始使用") && ClaudeDesktopAccess.signInLabels.contains("Get started"),"native welcome entry recognized in both languages")
        check(ClaudeDesktopAccess.accountText(value:"",label:"owned@example.test")=="owned@example.test","account identity falls back to accessible text label")
        check(ClaudeDesktopAccess.accountText(value:"owned@example.test",label:"Account")=="owned@example.test","account identity preserves AXValue when available")
        check(DesktopLoginResume(accountID:"A0123456789abcdef").valid(),"restart continuation accepts scoped account")
        check(!DesktopLoginResume(accountID:"../invalid").valid() && !DesktopLoginResume(accountID:"valid",createdAt:Date().addingTimeInterval(-601)).valid(),"invalid or expired restart continuation rejected")
        for label in ["发送给 Claude","Message Claude","今天有什么可以为您做些什么","How can I help you today?","Prompt"] {
            check(ClaudeDesktopAccess.composerLabel(label),"recognizes actual composer label: \(label)")
        }
        for label in ["Email address","邮箱地址","电子邮件"] {
            check(ClaudeDesktopAccess.emailLabel(label),"recognizes actual email field: \(label)")
        }
        check(!ClaudeDesktopAccess.composerLabel("Search chats") && !ClaudeDesktopAccess.composerLabel("验证码"),"search and verification fields never count as a composer")
        check(!ClaudeDesktopAccess.emailLabel("Password") && !ClaudeDesktopAccess.emailLabel("Search"),"unrelated fields never receive email")
        check(ClaudeDesktopAccess.inheritedURL(nil,text:"",parent:official)==official,"missing AXURL inherits official web area origin")
        check(ClaudeDesktopAccess.inheritedURL(URL(string:""),text:"",parent:official)==official,"empty relative AXURL does not erase inherited origin")
        check(ClaudeDesktopAccess.inheritedURL(nil,text:"  ",parent:official)==official,"blank AXURL inherits origin")
        check(ClaudeDesktopAccess.inheritedURL(nil,text:"",parent:nil)==nil,"missing origin stays untrusted")
        for raw in ["https://untrusted.example/new","http://claude.ai/new","/relative","file:///local"] {
            let resolved=ClaudeDesktopAccess.inheritedURL(nil,text:raw,parent:official)
            check(resolved != nil && !AccountLoginPolicy.navigation(resolved!),"explicit nonofficial URL cannot inherit trusted origin: \(raw)")
        }
        check(ClaudeDesktopAccess.inheritedURL(nil,text:official.absoluteString,parent:nil)==official,"text AXURL starts a trusted web area")
        func account(_ email:String="owned@example.test")->ClaudeDeviceAccount{.init(id:"A0123456789abcdef",label:"Fixture",email:email,tier:"free",state:"assigned",expiresAt:nil,hasInvite:false,loginMode:"gmail_automatic")}
        func status()->GuardStatus{var s=GuardStatus();s.generation="fixture-generation";s.owner=getuid();s.phase="protected";s.mode="protected";s.firewallLoaded=true;s.ipv6Blocked=true;s.dnsApplied=true;s.networkConflicts=[];s.checkedAt=Date();s.networkConflictCheckedAt=Date();return s}
        func base()->ClaudeDesktopLogin.Dependencies{.init(account:{account()},status:{status()},launch:{},trusted:{true},observe:{.authenticated("owned@example.test")},perform:{_ in true},beginMail:{_ in preconditionFailure("unexpected mail authorization")},mail:{_ in nil},report:{_ in preconditionFailure("unexpected report")},cancel:{},sleep:{_ in try await Task.sleep(nanoseconds:1_000_000)})}
        func wait(_ flow:ClaudeDesktopLogin,seconds:Double=3)async throws{let deadline=Date().addingTimeInterval(seconds);while !flow.progress.finished && !flow.progress.failed,Date()<deadline{try await Task.sleep(nanoseconds:5_000_000)}}
        var d=base(),launches=0,observations=0
        d.launch={launches+=1};d.observe={observations+=1;return .authenticated("owned@example.test")}
        let existing=ClaudeDesktopLogin(d,changed:{_ in});existing.start();try await wait(existing)
        check(existing.progress.finished && existing.progress.percent==100 && launches==1 && observations==2,"existing identity is rechecked without reopening the app and dismissing its menu")
        d=base();var finalPage=ClaudeDesktopLogin.Observation.authenticated("owned@example.test"),finalLaunches=0,reopened=0
        d.launch={finalLaunches+=1}
        var finalReads=0
        d.observe={finalReads+=1;if finalReads==2{finalPage = .accountMenu};return finalPage};d.perform={action in if action == .openAccountMenu{reopened+=1;finalPage = .authenticated("owned@example.test")};return true}
        let collapsed=ClaudeDesktopLogin(d,changed:{_ in});collapsed.start();try await wait(collapsed)
        check(collapsed.progress.finished && reopened==1 && finalLaunches==1,"a dismissed account menu is reopened for verification without repeated app launches")
        d=base();observations=0
        d.observe={observations+=1;return observations==2 ? .waiting:.authenticated("owned@example.test")}
        let transient=ClaudeDesktopLogin(d,changed:{_ in});transient.start();try await wait(transient)
        check(transient.progress.finished && observations==3,"temporary accessibility tree rebuild is retried during final verification")
        d=base();observations=0
        d.observe={observations+=1;return .authenticated(observations==1 ? "owned@example.test":"other@example.test")}
        let finalMismatch=ClaudeDesktopLogin(d,changed:{_ in});finalMismatch.start();try await wait(finalMismatch)
        check(finalMismatch.progress.failed && !finalMismatch.progress.finished,"changed final account never passes verification")
        d=base();observations=0
        d.observe={observations+=1;return observations==1 ? .authenticated("owned@example.test"):.accountMenu}
        let unreadable=ClaudeDesktopLogin(d,changed:{_ in});unreadable.start();try await wait(unreadable)
        check(unreadable.progress.failed && observations==9,"unreadable final identity stops after bounded retries without false success")
        d=base();d.observe={.authenticated("other@example.test")}
        let mismatch=ClaudeDesktopLogin(d,changed:{_ in});mismatch.start();try await wait(mismatch)
        check(mismatch.progress.failed && mismatch.progress.percent<100 && mismatch.progress.detail.contains("其他账号"),"wrong desktop account never logs out or reports success")
        d=base();var page=ClaudeDesktopLogin.Observation.email,actions=[ClaudeDesktopLogin.Action](),begins=0,reports=0,receipts=0,submitted=false
        d.observe={page};d.beginMail={email in check(email=="owned@example.test","mail grant bound to selected identity");begins+=1}
        d.mail={email in receipts+=1;return AccountLoginMail(payload:["email":email,"code":"123456","display_until":Date().addingTimeInterval(50).timeIntervalSince1970],email:email,leaseExpiry:Date().addingTimeInterval(60))}
        d.perform={action in actions.append(action);switch action{case .email:page = .code;return true;case .code:if !submitted{submitted=true;return false};page = .authenticated("owned@example.test");return true;default:return true}}
        d.report={_ in reports+=1}
        var percentages=[Int]();let code=ClaudeDesktopLogin(d,changed:{percentages.append($0.percent)});code.start();try await wait(code,seconds:9)
        check(code.progress.finished && begins==1 && reports==1 && receipts==2,"same code retried after transition; success waits for native identity")
        check(actions.filter{if case .code=$0{return true};return false}.count==2,"failed submission is not recorded as consumed")
        check(percentages.contains(60) && percentages.contains(75) && percentages.last==100,"progress reflects receipt submission and desktop confirmation milestones")
        d=base();page = .email;var openedLinks=0,linkReports=0
        d.observe={page};d.beginMail={_ in}
        d.perform={action in if case .email=action{page = .mail};return true}
        d.mail={email in AccountLoginMail(payload:["email":email,"login_url":"https://claude.ai/magic-link?token=fixture","display_until":Date().addingTimeInterval(50).timeIntervalSince1970],email:email,leaseExpiry:Date().addingTimeInterval(60))}
        d.openMailLink={url in openedLinks+=1;check(AccountLoginPolicy.mailLink(url),"only official recipient-scoped link is opened");page = .authenticated("owned@example.test");return true}
        d.report={_ in linkReports+=1}
        let linkFlow=ClaudeDesktopLogin(d,changed:{_ in});linkFlow.start();try await wait(linkFlow)
        check(linkFlow.progress.finished && openedLinks==1 && linkReports==1,"mail link proceeds to verified native identity before completion")
        d.observe={page};page = .email;openedLinks=0;d.openMailLink={_ in openedLinks+=1;return true};d.report={_ in preconditionFailure("browser opening cannot count as desktop login")}
        let linkPending=ClaudeDesktopLogin(d,changed:{_ in});linkPending.start(limit:0.15);try await wait(linkPending)
        check(linkPending.progress.failed && openedLinks==1 && linkPending.progress.percent==75,"opened link is not repeated or reported as success without desktop identity")
        page = .email;d.openMailLink={_ in false}
        let linkFailure=ClaudeDesktopLogin(d,changed:{_ in});linkFailure.start();try await wait(linkFailure)
        check(linkFailure.progress.failed && linkFailure.progress.detail.contains("无需打开邮箱"),"link opening failure gives retry guidance without requiring a customer mailbox")
        d=base();d.observe={.mail}
        let previousAttempt=ClaudeDesktopLogin(d,changed:{_ in});previousAttempt.start();try await wait(previousAttempt)
        check(previousAttempt.progress.failed && previousAttempt.progress.detail.contains("上一次") && previousAttempt.progress.detail.contains("无需打开邮箱"),"unrelated old verification ends with scoped restart guidance instead of hanging")
        d=base();var trusted=false;d.trusted={trusted};var opened=0;d.launch={opened+=1}
        let permission=ClaudeDesktopLogin(d,changed:{_ in});permission.start();try await Task.sleep(nanoseconds:30_000_000)
        check(permission.progress.needsPermission && !permission.progress.finished && opened==1,"missing accessibility permission shows recovery after launching app")
        try await Task.sleep(nanoseconds:100_000_000)
        check(permission.progress.needsPermission && permission.progress.remaining==0 && !permission.progress.failed,"permission is an explicit setup step without a fake countdown")
        trusted=true;permission.start();try await wait(permission);check(permission.progress.finished,"permission resume rechecks real state and completes")
        d=base();var accountReads=0;d.account={accountReads+=1;return account(accountReads==1 ? "owned@example.test":"changed@example.test")}
        let revoked=ClaudeDesktopLogin(d,changed:{_ in});revoked.start();try await wait(revoked);check(revoked.progress.failed && revoked.progress.percent<100,"assignment change prevents confirmation")
        d=base();d.observe={.manual("Complete official verification")}
        let manual=ClaudeDesktopLogin(d,changed:{_ in});manual.start(limit:0.08);try await wait(manual)
        check(manual.progress.failed && manual.progress.detail.contains("超时") && manual.progress.percent<100,"manual challenge ends in visible timeout without fake success")
        d=base();d.account={try await Task.sleep(nanoseconds:8_000_000_000);return account()}
        let hung=ClaudeDesktopLogin(d,changed:{_ in});let start=Date();hung.start(limit:0.05);try await wait(hung)
        check(hung.progress.failed && Date().timeIntervalSince(start)<1,"independent watchdog stops hanging service call")
        d=base();var lateLaunch=0;d.launch={lateLaunch+=1};d.account={try? await Task.sleep(nanoseconds:1_000_000_000);return account()}
        let cancelled=ClaudeDesktopLogin(d,changed:{_ in});cancelled.start();try await Task.sleep(nanoseconds:5_000_000);cancelled.cancel();try await Task.sleep(nanoseconds:20_000_000)
        check(lateLaunch==0 && !cancelled.progress.finished,"late completion after cancellation cannot launch or report")
        d=base();var altered=false,codeWrites=0;page = .email
        d.status={var s=status();if altered{s.phase="paused"};return s}
        d.observe={page};d.beginMail={_ in}
        d.perform={action in if case .email=action{page = .code};if case .code=action{codeWrites+=1};return true}
        d.mail={email in altered=true;return AccountLoginMail(payload:["email":email,"code":"123456","display_until":Date().addingTimeInterval(30).timeIntervalSince1970],email:email,leaseExpiry:Date().addingTimeInterval(30))}
        let changedProtection=ClaudeDesktopLogin(d,changed:{_ in});changedProtection.start();try await wait(changedProtection)
        check(changedProtection.progress.failed && codeWrites==0,"protection loss after mail prevents code submission")
        d=base();page = .email;d.observe={page};d.beginMail={_ in};d.perform={action in if case .email=action{page = .authenticated("owned@example.test")};return true};d.report={_ in throw ChengluError.message("Fixture report unavailable")}
        let unreported=ClaudeDesktopLogin(d,changed:{_ in});unreported.start();try await wait(unreported)
        check(unreported.progress.failed && unreported.progress.percent<100,"failed completion report keeps popup open with reason")
        let ui=ClaudeDesktopLoginWindow(accountID:"fixture",dependencies:{base()})
        let size=ui.window!.contentLayoutRect.size
        check(size.width<=560 && size.height<=400 && !ui.window!.styleMask.contains(.resizable),"desktop login is compact and cannot become a huge web page")
        ui.presentation.progress = .init(percent:75,title:"已提交验证码",detail:"正在等待 Claude 确认登录，随后核对客户端账号。",remaining:138)
        try await Task.sleep(nanoseconds:50_000_000)
        let root=ui.window!.contentView!;root.layoutSubtreeIfNeeded()
        let folder=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("test-output/desktop-login")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        if let bitmap=root.bitmapImageRepForCachingDisplay(in:root.bounds){root.cacheDisplay(in:root.bounds,to:bitmap);if let bytes=bitmap.representation(using:.png,properties:[:]){try bytes.write(to:folder.appendingPathComponent("progress.png"))}}
        ui.presentation.progress = .init(percent:15,title:"先完成一次系统授权",detail:"在系统设置中开启澄路的辅助功能。已开启仍未生效时，点击“重启澄路并继续”；原线路保持运行。",remaining:0,needsPermission:true)
        try await Task.sleep(nanoseconds:50_000_000);root.layoutSubtreeIfNeeded()
        if let bitmap=root.bitmapImageRepForCachingDisplay(in:root.bounds){root.cacheDisplay(in:root.bounds,to:bitmap);if let bytes=bitmap.representation(using:.png,properties:[:]){try bytes.write(to:folder.appendingPathComponent("permission.png"))}}
        ui.close()
        print("All \(passed) desktop login fixture checks passed; no real mail, accessibility automation or external login performed")
    }
}
