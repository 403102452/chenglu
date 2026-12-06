import AppKit

/// Native UI only. Mail bodies and credentials never enter the website DOM.
@MainActor final class AccountLoginMailCard:NSStackView {
    let title=NSTextField(labelWithString:"正在登录 Claude")
    let account=NSTextField(labelWithString:"")
    let detail=NSTextField(wrappingLabelWithString:"正在准备账号，请稍候。")
    let continueButton=NSButton(title:"继续登录",target:nil,action:nil)
    let refreshButton=NSButton(title:"检查新邮件",target:nil,action:nil)
    let reloadButton=NSButton(title:"重新加载官方页",target:nil,action:nil)
    let closeButton=NSButton(title:"返回我的账号",target:nil,action:nil)
    let countdown=NSTextField(labelWithString:"")
    var onContinue:(()->Void)?
    var onRefresh:(()->Void)?
    var onReload:(()->Void)?
    var onClose:(()->Void)?

    init(){
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        edgeInsets=NSEdgeInsets(top:16,left:20,bottom:16,right:20)
        wantsLayer=true;layer?.backgroundColor=NSColor.controlBackgroundColor.cgColor
        title.font = .systemFont(ofSize:17,weight:.semibold)
        account.font = .systemFont(ofSize:13);account.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize:14);detail.maximumNumberOfLines=0
        detail.setContentCompressionResistancePriority(.required,for:.vertical)
        let actions=NSStackView(views:[continueButton,refreshButton,reloadButton,closeButton]);actions.spacing=10
        for button in [continueButton,refreshButton,reloadButton,closeButton]{button.bezelStyle = .rounded;button.controlSize = .large;button.isHidden=true}
        closeButton.isHidden=false
        countdown.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular);countdown.textColor = .secondaryLabelColor
        continueButton.target=self;continueButton.action=#selector(continueLogin)
        refreshButton.target=self;refreshButton.action=#selector(refreshMail)
        reloadButton.target=self;reloadButton.action=#selector(reloadPage)
        closeButton.target=self;closeButton.action=#selector(closeLogin)
        for view in [title,account,detail,countdown,actions]{addArrangedSubview(view)}
        detail.widthAnchor.constraint(equalTo:widthAnchor,constant:-40).isActive=true
        setAccessibilityLabel("Claude 登录验证")
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    func render(email:String,status:String,detail text:String,mail:AccountLoginMail?=nil,canRefresh:Bool=false,busy:Bool=false,remaining:Int?=nil,canReload:Bool=false){
        let changed=title.stringValue != status
        title.stringValue=status;account.stringValue=email.isEmpty ? "":"账号："+email
        detail.stringValue=text
        continueButton.title=mail?.code == nil ? "继续登录":"填入验证码并继续"
        continueButton.isHidden=mail==nil;continueButton.isEnabled=mail?.isValid()==true && !busy
        refreshButton.isHidden = !canRefresh;refreshButton.isEnabled = !busy
        reloadButton.isHidden = !canReload;reloadButton.isEnabled = !busy
        countdown.isHidden=remaining==nil
        countdown.stringValue=remaining.map{"本次登录剩余 \(max(0,$0)) 秒；超时后停止等待，可返回重试。"} ?? ""
        if changed{NSAccessibility.post(element:title,notification:.valueChanged)}
    }
    @objc private func continueLogin(){onContinue?()}
    @objc private func refreshMail(){onRefresh?()}
    @objc private func reloadPage(){onReload?()}
    @objc private func closeLogin(){onClose?()}
}
