import SwiftUI

struct FirstUseView:View {
    @EnvironmentObject var model:AppModel
    let finish:(Page?)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:7) {
                    Text("连接准备清单").font(.system(size:25,weight:.semibold))
                    Text("按当前设备、出口与检查结果更新；不会因关闭向导而标记完成。").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer();Button("关闭"){finish(nil)}
            }
            Picker("使用方式",selection:Binding(get:{model.preparationUsesBusiness ? "managed" : "local"},set:{model.preferences.preparationRoute=$0;model.save();Task{await model.refreshPreparation()}})) {
                Text("自带出口").tag("local");Text("本机测试套餐").tag("managed")
            }.pickerStyle(.segmented)
            HStack {
                Text("\(model.preparationItems.filter{$0.state == .ready || $0.state == .notRequired}.count) / \(model.preparationItems.count) 项已有确认或无需处理").font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                if model.preparationBusy{ProgressView().controlSize(.small)}
                Button("刷新状态"){Task{await model.refreshPreparation()}}.disabled(model.preparationBusy)
            }
            ScrollView {
                VStack(spacing:12) {
                    ForEach(model.preparationItems){item in
                        HStack(alignment:.top,spacing:14) {
                            Image(systemName:symbol(item.state)).foregroundStyle(color(item.state)).font(.system(size:18)).frame(width:24)
                            VStack(alignment:.leading,spacing:6) {
                                HStack{Text(item.title).font(.system(size:14,weight:.semibold));Text(item.state.rawValue).font(.system(size:11)).foregroundStyle(color(item.state))}
                                Text(item.detail).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }
                            Spacer(minLength:8)
                            Button(item.action){navigate(item.id)}.font(.system(size:12)).disabled(model.preparationBusy)
                        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Style.surface,in:RoundedRectangle(cornerRadius:10))
                    }
                }
            }
            Text("操作后可通过窗口顶部“准备清单”返回。测试订单和库存不产生真实权益；连接就绪或单项确认不等于所有防泄漏检查通过。").font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack{Button("打开本机业务"){model.businessSection="account";finish(.business)};Spacer();Button("返回客户端"){finish(nil)}.buttonStyle(.borderedProminent)}
        }.padding(28).frame(width:760,height:660).tint(Style.accent)
        .task {
            await model.refreshPreparation()
            while !Task.isCancelled {
                do{try await Task.sleep(nanoseconds:15_000_000_000)}catch{return}
                guard !Task.isCancelled else{return};await model.refreshPreparation()
            }
        }
    }
    private func navigate(_ id:String) {
        switch id {
        case "license":if model.preparationUsesBusiness{model.businessSection="devices";finish(.business)}else{finish(.profiles)}
        case "account":model.businessSection="accounts";finish(.business)
        case "exit":if model.preparationUsesBusiness{model.businessSection="exits";finish(.business)}else{finish(.profiles)}
        case "connection":finish(.overview)
        case "check":finish(.diagnostics)
        default:finish(.settings)
        }
    }
    private func symbol(_ state:PreparationItem.State)->String {
        switch state{case .ready:return "checkmark.circle";case .notRequired:return "minus.circle";case .attention:return "exclamationmark.circle";case .unknown:return "questionmark.circle";case .pending:return "circle"}
    }
    private func color(_ state:PreparationItem.State)->Color {state == .ready ? Style.accent : state == .attention ? .orange : .secondary}
}
