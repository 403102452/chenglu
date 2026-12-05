import AppKit

/// Native UI only. Mail bodies and credentials never enter the website DOM.
@MainActor final class AccountLoginMailCard:NSStackView {
    let title=NSTextField(labelWithString:"正在登录 Claude")
    let account=NSTextField(labelWithString:"")
    let detail=NSTextField(wrappingLabelWithString:"正在准备账号，请稍候。")
    let continueButton=NSButton(title:"继续登录",target:nil,action:nil)
    let refreshButton=NSButton(title:"检查新邮件",target:nil,action:nil)
    var onContinue:(()->Void)?
    var onRefresh:(()->Void)?

    init(){
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=8
        edgeInsets=NSEdgeInsets(top:16,left:20,bottom:16,right:20)
        wantsLayer=true;layer?.backgroundColor=NSColor.controlBackgroundColor.cgColor
        title.font = .systemFont(ofSize:17,weight:.semibold)
        account.font = .systemFont(ofSize:13);account.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize:14);detail.maximumNumberOfLines=3
        detail.setContentCompressionResistancePriority(.required,for:.vertical)
        let actions=NSStackView(views:[continueButton,refreshButton]);actions.spacing=10
        for button in [continueButton,refreshButton]{button.bezelStyle = .rounded;button.controlSize = .large;button.isHidden=true}
        continueButton.target=self;continueButton.action=#selector(continueLogin)
        refreshButton.target=self;refreshButton.action=#selector(refreshMail)
        for view in [title,account,detail,actions]{addArrangedSubview(view)}
        detail.widthAnchor.constraint(equalTo:widthAnchor,constant:-40).isActive=true
        setAccessibilityLabel("Claude 登录验证")
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    func render(email:String,status:String,detail text:String,mail:AccountLoginMail?=nil,canRefresh:Bool=false,busy:Bool=false){
        let changed=title.stringValue != status
        title.stringValue=status;account.stringValue=email.isEmpty ? "":"账号："+email
        detail.stringValue=text
        continueButton.title=mail?.code == nil ? "继续登录":"填入验证码并继续"
        continueButton.isHidden=mail==nil;continueButton.isEnabled=mail?.isValid()==true && !busy
        refreshButton.isHidden = !canRefresh;refreshButton.isEnabled = !busy
        if changed{NSAccessibility.post(element:title,notification:.valueChanged)}
    }
    @objc private func continueLogin(){onContinue?()}
    @objc private func refreshMail(){onRefresh?()}
}
