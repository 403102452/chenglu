import SwiftUI

extension AppModel {
    func clientPermit(allowInteraction:Bool=false)async throws->SubscriptionPermit {
        let runtime=BusinessRuntime.shared
        await runtime.start()
        guard runtime.ready else{throw ChengluError.message(runtime.detail)}
        let id=try ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))
        let rawID=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
        let nonce=UUID().uuidString
        let token=try await Task.detached(priority:.userInitiated){try KeychainStore.get(id,allowInteraction:allowInteraction)}.value
        let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:await runtime.request("/device/preparation",token:token,body:["nonce":nonce]))
        let permit=SubscriptionPermit(envelope:envelope,keyPEM:try runtime.publicKey(),deviceID:rawID,nonce:nonce)
        _ = try permit.verified();return permit
    }
    func refreshClientActivation(allowInteraction:Bool=false)async {
        guard !activationBusy else{return};activationBusy=true;defer{activationBusy=false;activationChecked=true}
        guard !screeningBindingMissing else{clientActivated=false;activationDetail="请输入商家发给你的激活码。激活后可直接导入并连接自己的订阅。";return}
        do{let permit=try await clientPermit(allowInteraction:allowInteraction);let status=try permit.verified();clientActivated=true;activationDetail=status.mode=="local-sandbox" ? "本机验收授权有效" : "客户端授权有效"}
        catch{clientActivated=false;activationDetail="授权尚未确认："+friendly(error)}
    }
    func activateClient(code:String)async {
        guard !activationBusy else{return}
        let code=code.trimmingCharacters(in:.whitespacesAndNewlines).uppercased(),runtime=BusinessRuntime.shared
        guard ClientActivationPolicy.validCode(code,website:runtime.websiteManaged) else{activationDetail="激活码格式不正确，请完整粘贴商家提供的激活码。";return}
        activationBusy=true;activationDetail="正在验证激活码…"
        do {
            await runtime.start();guard runtime.ready else{throw ChengluError.message(runtime.detail)}
            if runtime.websiteManaged {
                if let error=await activateWebsiteDevice(["code":code]){throw ChengluError.message(error)}
            }else{
                let installation=try MachineIdentity.installation()
                if activationRetryCode != WebsiteActivationIntent.digest(code) || Date().timeIntervalSince(activationRequestDate)>240{activationRetryCode=WebsiteActivationIntent.digest(code);activationRequestID=UUID().uuidString;activationRequestDate=Date()}
                let data=try await runtime.request("/client/activate",body:["code":code,"installation":installation,"requestKey":activationRequestID])
                let credentials=try ClientActivationPolicy.verify(data,keyPEM:runtime.publicKey(),code:code,installation:installation,requestKey:activationRequestID)
                if let error=await acceptBusinessActivation(["deviceId":credentials.deviceId,"deviceToken":credentials.deviceToken]){throw ChengluError.message(error)}
            }
            _ = try await clientPermit();clientActivated=true;activationDetail="激活成功，可以使用自己的订阅。";activationRetryCode=""
            log("客户端已激活","授权已验证，无需单独填写设备绑定表单。")
        }catch{activationDetail=friendly(error);clientActivated=false}
        activationBusy=false;activationChecked=true
    }
    func connectionProvider(_ profile:Profile)async throws->(Data,String?) {
        if profile.managedExitID != nil{return try await screenedProvider(profile)}
        let source=try Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName))
        let raw=try NodeScreeningPolicy.rawNodes(await ProtectionBridge.rawProvider(source)),catalog=try SubscriptionCatalog.make(raw)
        let permitted=Set(catalog.filter{$0.exclusion==nil}.map(\.identity))
        let report=(try? Data(contentsOf:screeningFile(profile.id))).flatMap{try? JSONDecoder().decode(NodeScreeningReport.self,from:$0)}
        var denied=Set<String>()
        if let report,report.current(source:source,profileID:profile.id){
            for row in report.results {
                if let ip=row.ipv4,let receipt=reputationReceipt(report,ip:ip),receipt.verdict=="excluded"{denied.insert(row.id)}
            }
        }
        var seen=Set<String>(),nodes=[[String:Any]]()
        for node in raw{let id=try NodeScreeningPolicy.identity(node);if permitted.contains(id),!denied.contains(id),seen.insert(id).inserted{nodes.append(node)}}
        guard !nodes.isEmpty else{throw ChengluError.message("订阅中没有可连接线路：请查看协议解析或已确认的高风险筛选结果。")}
        let data=try JSONSerialization.data(withJSONObject:["proxies":NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":nodes]))],options:.withoutEscapingSlashes)
        return (data,nil)
    }
}

struct ClientRootView:View {
    @EnvironmentObject var model:AppModel
    var body:some View {
        Group{if model.clientActivated{MainView()}else{ClientActivationView()}}
            .task{await model.refreshClientActivation()}
    }
}
struct ClientActivationView:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var code=""
    @FocusState private var focused:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:22){
            Label("澄路",systemImage:"point.3.connected.trianglepath.dotted").font(.system(size:28,weight:.semibold)).foregroundStyle(Style.accent)
            Text("激活客户端").font(.system(size:30,weight:.semibold))
            Text("输入商家提供的激活码，即可使用自己的订阅。无需先登录账号或单独绑定设备；激活成功后，下次启动会自动验证授权。")
                .font(.system(size:14)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            VStack(alignment:.leading,spacing:8){
                Text("激活码").font(.system(size:14,weight:.medium))
                SecureField("粘贴完整激活码",text:$code).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
                    .onSubmit{activate()}.disabled(model.activationBusy)
                Text(model.activationDetail).font(.system(size:13)).foregroundStyle(model.clientActivated ? Style.accent : .secondary).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            HStack(spacing:14){
                Button("验证并激活"){activate()}.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.activationBusy || code.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                if model.activationBusy{ProgressView().controlSize(.small)}
                Button("读取已有授权"){Task{await model.refreshClientActivation(allowInteraction:true)}}.disabled(model.activationBusy)
            }
            if model.hasActiveSession{Button("恢复澄路接管前的网络"){model.networkRiskAction = .disconnect}}
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "") · 激活不会更改现有代理或自动切换线路")
                .font(.system(size:12)).foregroundStyle(.secondary)
        }.padding(40).frame(maxWidth:640).frame(maxWidth:.infinity,maxHeight:.infinity).background(Style.background)
            .onAppear{focused=true}
            .sheet(item:$model.networkRiskAction){action in NetworkRiskConfirmation(action:action).environmentObject(model)}
    }
    private func activate(){guard !model.activationBusy else{return};Task{await model.activateClient(code:code);if model.clientActivated{code=""}}}
}
