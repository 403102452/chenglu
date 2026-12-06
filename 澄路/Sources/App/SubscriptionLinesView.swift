import SwiftUI

extension AppModel {
    func loadCatalog(_ profile:Profile)async {
        do {
            let url=Paths.profiles.appendingPathComponent(profile.fileName),source=try Data(contentsOf:url)
            let raw=try await ProtectionBridge.rawProvider(source)
            let rows=try SubscriptionCatalog.make(NodeScreeningPolicy.rawNodes(raw))
            guard try Data(contentsOf:url)==source else{catalogs[profile.id]=nil;catalogErrors[profile.id]="订阅已变化，请重新读取。";return}
            catalogs[profile.id]=rows;catalogErrors[profile.id]=nil
            preparedLines[profile.id]=[]
            if profile.managedExitID==nil {
                let (provider,_)=try await connectionProvider(profile)
                preparedLines[profile.id]=try NodePolicy.sanitize(provider).compactMap{($0["name"] as? String).map{"节点 / "+$0}}
            }else if profile.managedExitID != nil,profileScreeningSummary(profile).ready {
                // Selection is an intent only. The privileged start path still
                // fetches and verifies the authoritative signed configuration.
                preparedLines[profile.id]=try NodePolicy.sanitize(raw).compactMap{($0["name"] as? String).map{"节点 / "+$0}}
            }
        }catch{catalogs[profile.id]=nil;catalogErrors[profile.id]="订阅读取未完成："+error.localizedDescription}
    }
    func choosePreparedLine(_ name:String,profile:Profile){
        guard screeningSelectionAllowed,preparedLines[profile.id]?.contains(name)==true,
              let i=profiles.firstIndex(where:{$0.id==profile.id}) else{return}
        profiles[i].selectedLine=name;save()
    }
    func admission(_ row:NodeScreeningResult,report:NodeScreeningReport)->NodeScreeningResult.Verdict {
        guard let profile=profiles.first(where:{$0.id==report.profileID}),let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)),report.current(source:source,profileID:profile.id) else{return .unknown}
        if let ip=row.ipv4,reputationReceipt(report,ip:ip)?.verdict=="excluded"{return .excluded}
        guard row.verdict == .passed else{return row.verdict}
        guard let ip=row.ipv4,reputationReceipt(report,ip:ip) != nil else{return .unknown}
        return reputationExits(report).contains(ip) ? .passed : .unknown
    }
}

struct SubscriptionLinesView:View {
    @EnvironmentObject var model:AppModel
    let profile:Profile
    @LocalState private var expanded=false
    var body:some View {
        SurfaceCard(padding:16) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("订阅识别明细").font(.system(size:14,weight:.semibold))
                    Spacer()
                    Button("重新读取"){Task{await model.loadCatalog(profile)}}.disabled(model.importBusy)
                }
                if let rows=model.catalogs[profile.id] {
                    let candidates=rows.filter{$0.exclusion==nil}.count
                    Text("已识别 \(rows.count) 个条目 · \(candidates) 条候选线路 · \(rows.count-candidates) 个占位、重复或不支持条目")
                        .font(.system(size:12,weight:.medium))
                    Text("激活后可固定选择一条线路直接连接。检测单独展示连通性、站点验证与信誉；已确认高风险的线路会排除，未测成不代表纯净度低。")
                        .font(.system(size:12)).foregroundStyle(.secondary)
                    if let lines=model.preparedLines[profile.id],!lines.isEmpty,(!model.canSelectLine || model.guardStatus.phase=="blocked") {
                        Menu("手动选择固定线路") {
                            ForEach(lines,id:\.self){name in Button(name){model.choosePreparedLine(name,profile:profile)}}
                        }.disabled(!model.screeningSelectionAllowed)
                        if model.guardStatus.phase=="blocked" {
                            Button("按固定选择重新连接"){Task{await model.connect()}}
                                .disabled(!model.canRequestConnection || model.guardBusy)
                        }
                        Text("固定选择："+(model.profiles.first{$0.id==profile.id}?.selectedLine ?? lines[0])).font(.system(size:12))
                    }
                    DisclosureGroup("查看全部线路与解析结果",isExpanded:$expanded) {
                        ScrollView {
                            LazyVStack(alignment:.leading,spacing:9) {
                                ForEach(rows){row in
                                    HStack(alignment:.top) {
                                        VStack(alignment:.leading,spacing:3) {
                                            Text(row.name).font(.system(size:13,weight:.medium))
                                            Text(row.exclusion ?? "解析成功，线路是否可用见体检结果。")
                                                .font(.system(size:12)).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(row.protocolName.uppercased()).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                                        StatusPill(text:row.exclusion==nil ? "候选线路" : "已筛除",tone:row.exclusion==nil ? .neutral : .caution)
                                    }.padding(.vertical,5)
                                }
                            }
                        }.frame(maxHeight:160)
                    }
                }else if let error=model.catalogErrors[profile.id] {
                    Text(error).font(.system(size:12)).foregroundStyle(Style.danger)
                }else{HStack{ProgressView().controlSize(.small);Text("正在读取本地订阅…").font(.system(size:12))}}
            }
        }
        .task(id:profile){await model.loadCatalog(profile);expanded=(model.catalogs[profile.id]?.count ?? 0)<=4}
    }
}
