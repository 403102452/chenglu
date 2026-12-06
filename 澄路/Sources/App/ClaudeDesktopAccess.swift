import AppKit
import ApplicationServices

/// Only the signed Claude process is inspected. Unknown layouts stay manual;
/// there are no coordinate clicks, cookie extraction or undocumented callbacks.
actor ClaudeDesktopAccess {
    private var pid:pid_t=0
    func attach(_ value:pid_t){pid=value}
    private struct Node {let element:AXUIElement;let role:String;let label:String;let menu:Bool;let sidebar:Bool;let url:URL?;let enabled:Bool}
    private func attribute(_ e:AXUIElement,_ name:String)->CFTypeRef? {
        var value:CFTypeRef?;guard AXUIElementCopyAttributeValue(e,name as CFString,&value) == .success else{return nil};return value
    }
    private func string(_ e:AXUIElement,_ name:String)->String {
        let value=attribute(e,name)
        return value as? String ?? (value as? NSAttributedString)?.string ?? ""
    }
    nonisolated static func accountText(value:String,label:String)->String {value.isEmpty ? label:value}
    nonisolated static func inheritedURL(_ value:URL?,text:String,parent:URL?)->URL? {
        if let value,!value.absoluteString.isEmpty{return value}
        let text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        // An absent AXURL must inherit its web area's origin. URL(string: "")
        // produces a non-nil relative URL, which used to erase that origin.
        guard !text.isEmpty else{return parent}
        return URL(string:text)
    }
    private func nodes()throws->[Node] {
        try Task.checkCancellation()
        guard pid>0,let app=NSRunningApplication(processIdentifier:pid),app.bundleIdentifier==ClaudeDesktopLauncher.bundleID,
              let path=app.executableURL?.path,ManagedProcesses.anthropicSigned(path) else{throw ChengluError.message("Claude 客户端已退出或无法确认官方签名，请重新打开后重试。")}
        let root=AXUIElementCreateApplication(pid);AXUIElementSetMessagingTimeout(root,0.15)
        var queue:[(AXUIElement,Bool,Bool,URL?)]=[(root,false,false,nil)],out=[Node](),index=0
        let end=Date().addingTimeInterval(2)
        while index<queue.count,index<500,Date()<end {
            try Task.checkCancellation();let (e,inMenu,inSidebar,parentURL)=queue[index];index+=1
            let role=string(e,kAXRoleAttribute)
            let labels=[string(e,kAXTitleAttribute),string(e,kAXDescriptionAttribute),string(e,kAXPlaceholderValueAttribute)].filter{!$0.isEmpty}
            let label=labels.reduce(into:[String]()){if !$0.contains($1){$0.append($1)}}.joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
            let isMenu=inMenu || role==kAXMenuRole || ["账户","帐户","Account"].contains(label)
            let sidebar=inSidebar || ["侧边栏","Sidebar"].contains(label)
            let rawURL=attribute(e,kAXURLAttribute)
            let url=Self.inheritedURL(rawURL as? URL,text:rawURL as? String ?? "",parent:parentURL)
            // Read static text only inside account menus or the official login
            // page, never conversations or typed prompts.
            let loginPage=url.map{AccountLoginPolicy.navigation($0) && $0.path=="/login"} ?? false
            let safeLabel=(isMenu || loginPage) && role==kAXStaticTextRole ? Self.accountText(value:string(e,kAXValueAttribute),label:label):label
            out.append(Node(element:e,role:role,label:safeLabel,menu:isMenu,sidebar:sidebar,url:url,enabled:(attribute(e,kAXEnabledAttribute) as? Bool) != false))
            if let children=attribute(e,kAXChildrenAttribute) as? [AXUIElement]{queue.append(contentsOf:children.prefix(150).map{($0,isMenu,sidebar,url)})}
        }
        return out
    }
    private func official(_ n:Node)->Bool {n.url.map(AccountLoginPolicy.navigation)==true}
    nonisolated static func composerLabel(_ label:String)->Bool {
        ["prompt","message Claude","发送给 Claude","为您做些什么","How can I help"].contains{label.range(of:$0,options:.caseInsensitive) != nil}
    }
    nonisolated static func emailLabel(_ label:String)->Bool {
        ["email","邮箱","电子邮件"].contains{label.range(of:$0,options:.caseInsensitive) != nil}
    }
    nonisolated static let signInLabels=["Log in","Sign in","登录","Get started","开始使用"]
    nonisolated static func mailWaitingLabel(_ label:String)->Bool {
        label.range(of:"check your (email|inbox)|we.ve sent.{0,30}(email|link)|点击发送至以下邮箱地址的链接|查看.{0,10}邮箱|检查.{0,10}邮箱|收件箱中没有收到邮件",options:.regularExpression.union(.caseInsensitive)) != nil
    }
    private func composer(_ n:Node)->Bool {official(n) && n.enabled && [kAXTextAreaRole,kAXTextFieldRole].contains(n.role) && Self.composerLabel(n.label)}
    private func emailField(_ n:Node)->Bool {official(n) && n.role==kAXTextFieldRole && Self.emailLabel(n.label)}
    private func codeField(_ n:Node)->Bool {official(n) && n.role==kAXTextFieldRole && n.label.range(of:"^code$|verification code|one.time.code|验证码|6.digit",options:.regularExpression.union(.caseInsensitive)) != nil}
    private func accountButton(_ n:Node)->Bool {
        official(n) && [kAXPopUpButtonRole,kAXButtonRole].contains(n.role) &&
        (n.label.range(of:"^(user menu|account menu|用户菜单|账户菜单)$",options:.regularExpression.union(.caseInsensitive)) != nil ||
         (n.sidebar && n.role==kAXPopUpButtonRole && n.label.range(of:"\\b(Free|Pro|Max|Team|Enterprise)\\b",options:.regularExpression.union(.caseInsensitive)) != nil))
    }
    private func exact(_ n:Node,_ labels:[String])->Bool {n.role==kAXButtonRole && labels.contains(where:{$0.caseInsensitiveCompare(n.label) == .orderedSame})}
    private func identity(_ nodes:[Node])->String? {
        guard nodes.contains(where:composer) else{return nil}
        let values=Set(nodes.filter{$0.menu && official($0)}.compactMap{n->String? in
            guard let range=n.label.range(of:"[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}",options:.regularExpression.union(.caseInsensitive)) else{return nil}
            return String(n.label[range]).lowercased()
        })
        return values.count==1 ? values.first:nil
    }
    func observe()throws->ClaudeDesktopLogin.Observation {
        let all=try nodes(),safe=all.filter(official)
        if all.contains(where:{$0.url?.host=="portal.anthropic.com" && $0.url?.path.hasPrefix("/verify")==true}){return .manual("账号需要在 Anthropic 官方页面进一步验证。请按官方提示完成后继续；当前不会标记为登录完成。")}
        if let email=identity(all){return .authenticated(email)}
        if safe.contains(where:composer){return .accountMenu}
        if safe.contains(where:{$0.label.range(of:"verify you are human|确认您是真人|identity verification|身份验证|接受条款|accept terms",options:.regularExpression.union(.caseInsensitive)) != nil}){return .manual("请在 Claude 官方页面完成验证或阅读条款后自行操作。完成后将自动核对账号。")}
        if safe.filter(codeField).count==1{return .code}
        if safe.contains(where:{$0.url?.path=="/login" && Self.mailWaitingLabel($0.label)}){return .mail}
        if safe.filter(emailField).count==1{return .email}
        // Native welcome windows may have no URL; only a plain sign-in control
        // in the already verified process is allowed to initiate official auth.
        if all.filter({exact($0,Self.signInLabels)}).count==1{return .signIn}
        return .waiting
    }
    func perform(_ action:ClaudeDesktopLogin.Action)async throws->Bool {
        // Electron may acknowledge AXPress while its window is inactive without
        // opening the menu. Focus only when needed, then reacquire fresh nodes.
        // Reopening the application on every observation would collapse menus.
        _ = try nodes() // verifies process identity and official signer first
        if let app=NSRunningApplication(processIdentifier:pid),!app.isActive {
            guard app.activate(options:[.activateIgnoringOtherApps]) else{return false}
            try await Task.sleep(nanoseconds:350_000_000)
            try Task.checkCancellation()
        }
        let all=try nodes(),safe=all.filter(official)
        func press(_ matches:[Node])->Bool {
            guard matches.count==1,matches[0].enabled,!Task.isCancelled else{return false}
            return AXUIElementPerformAction(matches[0].element,kAXPressAction as CFString) == .success
        }
        switch action {
        case .openAccountMenu:
            if safe.contains(where:{$0.menu && ($0.role==kAXMenuRole || ["账户","帐户","Account"].contains($0.label))}){return true}
            return press(safe.filter(accountButton))
        case .closeAccountMenu:
            guard let menu=safe.first(where:{$0.menu && ($0.role==kAXMenuRole || ["账户","帐户","Account"].contains($0.label))}) else{return false}
            return AXUIElementPerformAction(menu.element,kAXCancelAction as CFString) == .success
        case .signIn:return press(all.filter{exact($0,Self.signInLabels)})
        case .email(let email),.code(let email):
            let isCode:Bool;if case .code=action{isCode=true}else{isCode=false}
            guard !safe.contains(where:composer) else{return false}
            if isCode, email.range(of:"^[0-9]{6}$",options:.regularExpression)==nil{return false}
            let fields=safe.filter{isCode ? codeField($0):emailField($0)}
            let buttons=safe.filter{exact($0,isCode ? ["Verify email","Verify email address","Continue","验证邮箱地址","验证","继续"]:["Continue with email","使用电子邮箱继续","Continue","继续"])}
            guard fields.count==1,buttons.count==1,!Task.isCancelled else{return false}
            guard AXUIElementSetAttributeValue(fields[0].element,kAXValueAttribute as CFString,email as CFString) == .success else{return false}
            return press(buttons)
        }
    }
}
