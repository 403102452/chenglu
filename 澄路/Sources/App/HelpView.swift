import SwiftUI

@MainActor
final class HelpModel:ObservableObject {
    @Published var catalog:HelpCatalog?
    @Published var savedAt:Date?
    @Published var busy=false
    @Published var detail="尚未缓存帮助。首次使用请启动本机业务服务并同步。"
    @Published var query=""
    private var file:URL{Paths.root.appendingPathComponent("published-help.json")}
    private func identity()throws->(String,String) {
        let runtime=BusinessRuntime.shared
        let data=try Data(contentsOf:runtime.folder.appendingPathComponent("secrets.json"))
        guard let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let id=object["instanceId"] as? String else{throw ChengluError.message("尚未建立本机业务实例，请先到业务中心启动服务。")}
        return (id,try runtime.publicKey())
    }
    func load(){
        if BusinessRuntime.shared.websiteManaged {catalog=nil;savedAt=nil;detail="官网授权模式：订单、账号领取、退款与售后在官网客户中心处理。";return}
        do {let (id,key)=try identity();if let (cache,value)=try HelpCache.load(file,keyPEM:key,instanceID:id){catalog=value;savedAt=cache.savedAt;detail="离线缓存 · 尚未检查是否有更新，已撤下内容可能仍在此副本中。"}}
        catch{catalog=nil;savedAt=nil;detail="没有可验证的离线帮助："+error.localizedDescription}
    }
    func sync()async {
        if BusinessRuntime.shared.websiteManaged {load();return}
        guard !busy else{return};busy=true;defer{busy=false}
        do {
            let runtime=BusinessRuntime.shared;await runtime.refresh()
            guard runtime.ready else{throw ChengluError.message("本机业务服务不可用，请启动后重试。")}
            let (id,key)=try identity(),nonce=UUID().uuidString
            let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:await runtime.request("/help",body:["nonce":nonce]))
            let value=try HelpCatalog.verify(envelope,keyPEM:key,instanceID:id,nonce:nonce,minimumRevision:catalog?.instanceId==id ? catalog!.revision : 0)
            let (currentID,currentKey)=try identity();guard currentID==id,currentKey==key else{throw ChengluError.message("同步期间业务实例已改变，请重试。")}
            let cache=HelpCache(envelope:envelope,savedAt:Date());try cache.save(file)
            catalog=value;savedAt=cache.savedAt;detail="已同步发布版本 \(value.revision)，现在可在后台停止或断网时阅读。"
        }catch{detail="同步未完成："+error.localizedDescription+(catalog==nil ? " 尚无离线缓存。" : " 继续显示上次缓存，内容可能已更新或撤下。")}
    }
}

struct HelpView:View {
    @StateObject private var model=HelpModel()
    var body:some View {
        VStack(alignment:.leading,spacing:18){
            HStack {Text("帮助与使用指南").font(.title2.bold());Spacer();if !BusinessRuntime.shared.websiteManaged {Button("同步已发布内容"){Task{await model.sync()}}.disabled(model.busy)};if model.busy{ProgressView().controlSize(.small)}}
            Text(model.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if let date=model.savedAt{Text("缓存时间："+date.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)}
            if BusinessRuntime.shared.websiteManaged {
                Text("1. 在官网核实付款并领取激活码，在这台 Mac 完成绑定。\n2. 商家配置真实线路后，先做出口检测，再开启系统防护。\n3. 软件、网络和会员分别记录权益；会员退款不会自动撤销软件。\n4. 线路异常可提交反馈，处理记录在官网工单中查看。换机前联系商家轮换旧线路凭据。\n5. 当前正式接入尚未提供独立浏览器检测及自动赔付，不能将本机检查视为实网验收。").textSelection(.enabled).font(.body)
            }
            TextField("搜索标题或正文",text:$model.query).textFieldStyle(.roundedBorder).accessibilityLabel("搜索帮助")
            if let catalog=model.catalog {
                let results=catalog.search(model.query)
                if results.isEmpty{Text(catalog.items.isEmpty ? "当前没有已发布的帮助内容。" : "没有找到匹配的帮助内容。").foregroundStyle(.secondary)}
                ForEach(results){item in
                    DisclosureGroup {
                        Text(verbatim:item.body).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10)
                        Text("本机运营管理发布 · 文章版本 \(item.version)").font(.caption).foregroundStyle(.secondary)
                    } label:{Text(verbatim:item.title).font(.headline)}
                    .padding(18).background(Style.surface,in:RoundedRectangle(cornerRadius:10))
                }
            }
            if !BusinessRuntime.shared.websiteManaged {Text("来源：本机业务服务的已发布帮助。正文按纯文本展示，链接不会自动打开；管理员可在业务中心的“运营管理 → 公告与帮助”维护内容。").font(.footnote).foregroundStyle(.secondary)}
        }.task{model.load();await model.sync()}
    }
}
