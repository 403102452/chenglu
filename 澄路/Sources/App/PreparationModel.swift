import Foundation

@MainActor
extension AppModel {
    var preparationUsesBusiness:Bool {
        if let route=preferences.preparationRoute{return route=="managed"}
        return selectedProfile?.managedExitID != nil || FileManager.default.fileExists(atPath:Paths.root.appendingPathComponent("business-device-id").path)
    }
    func refreshPreparation()async {
        guard !preparationBusy else{return};preparationBusy=true;defer{preparationBusy=false;preparationRefreshedAt=Date()}
        preparationProfilePresent=false;preparationProfileID=nil;preparationBusiness=nil
        await refreshGuardState()
        if let profile=selectedProfile,let attributes=try? FileManager.default.attributesOfItem(atPath:Paths.profiles.appendingPathComponent(profile.fileName).path),attributes[.type] as? FileAttributeType == .typeRegular,let size=attributes[.size] as? NSNumber,size.intValue>0,size.intValue<=ProfileImporter.maximumBytes {preparationProfilePresent=true;preparationProfileID=profile.id}
        let browser=BrowserProtection.evidence();preparationBrowserConfigured=browser.configured;preparationBrowserDetail=browser.detail
        preparationBusiness=nil
        guard preparationUsesBusiness else{preparationBusinessDetail="自带出口可直接使用，不要求购买本机测试套餐。";return}
        let file=Paths.root.appendingPathComponent("business-device-id")
        guard let raw=try? String(contentsOf:file,encoding:.utf8),let device=UUID(uuidString:raw) else{preparationBusinessDetail="尚未绑定本机测试设备，请到业务中心完成购买或试用及设备绑定。";return}
        do {
            let runtime=BusinessRuntime.shared;await runtime.refresh()
            guard runtime.ready else{throw ChengluError.message("本机业务后台未连接，不能确认授权或账号交付；可到业务中心启动服务后重试。")}
            let token=try KeychainStore.get(device,allowInteraction:false),nonce=UUID().uuidString
            let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:await runtime.request("/device/preparation",token:token,body:["nonce":nonce]))
            let result=try PreparationBusiness.verify(envelope,keyPEM:runtime.publicKey(),deviceID:raw,nonce:nonce)
            guard (try? String(contentsOf:file,encoding:.utf8))==raw,preparationUsesBusiness else{return}
            preparationBusiness=result;preparationBusinessDetail="已校验当前设备的本机测试授权与交付状态。"
        }catch{preparationBusinessDetail="授权或交付状态未确认："+error.localizedDescription}
    }
    var preparationItems:[PreparationItem] {
        let now=Date(),managed=preparationUsesBusiness
        let deviceID=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
        let business=preparationBusiness.flatMap{$0.valid(deviceID:deviceID,now:now) ? $0 : nil}
        let businessDetail=preparationBusiness != nil && business==nil ? "上次授权和交付确认已失效，请刷新状态。" : preparationBusinessDetail
        var items=[PreparationItem]()
        items.append(.init(id:"license",title:managed ? "本机授权与设备" : "使用方式",state:managed ? (business==nil ? .pending : .ready) : .notRequired,detail:managed ? (business==nil ? businessDetail : "当前设备授权有效；仅本机测试权益。") : "自带出口无需购买测试套餐。",action:managed ? "设备与授权" : "添加出口"))
        let filePresent=preparationProfilePresent && preparationProfileID==selectedProfile?.id
        let routeMatches=selectedProfile.map{managed ? $0.managedExitID != nil : $0.managedExitID==nil} ?? false
        items.append(.init(id:"exit",title:"当前出口",state:selectedProfile==nil ? .pending : !routeMatches ? .attention : filePresent ? .ready : .unknown,detail:selectedProfile==nil ? (managed ? "后台可用出口\(business?.availableExits ?? 0)个；添加或分配后同步到客户端，并选择出口。" : "尚未选择配置，请导入自己的节点或订阅。") : !routeMatches ? "当前配置与所选使用方式不同，请切换使用方式或选择对应出口。" : filePresent ? "已保存“\(selectedProfile!.name)”的配置文件；可连接性在下一步确认。" : "配置文件不存在或无法读取，请重新导入或同步。",action:managed ? "管理与同步出口" : "查看配置"))
        if managed {
            let state:PreparationItem.State=business==nil ? .unknown : !business!.accountRequired ? .notRequired : business!.accountAssigned ? .ready : .pending
            let detail=business==nil ? "先确认设备授权，再读取交付状态。" : !business!.accountRequired ? "当前套餐不包含账号交付。" : business!.accountAssigned ? "已分配本机测试库存；不代表真实第三方账号可登录。" : "套餐包含账号，但尚未分配库存；到业务中心查看，或在运营管理中补充并分配测试库存。"
            items.append(.init(id:"account",title:"账号交付",state:state,detail:detail,action:"查看账号交付"))
        }
        let connection=PreparationPolicy.connection(guardStatus,reachable:guardStatusReadable,now:now)
        items.append(.init(id:"connection",title:"系统防护连接",state:connection,detail:connection == .ready ? "后台已确认当前IPv4出口、规则和DNS状态；仍需独立实测核对绕行风险。" : guardStatusReadable ? guardStatus.detail : "未读到系统防护后台响应。首次连接会请求管理员授权；本地代理模式不计为系统防护。",action:"查看连接"))
        items.append(.init(id:"browser",title:"浏览器设置",state:preparationBrowserConfigured ? .ready : .unknown,detail:preparationBrowserDetail+"。策略读回不代替浏览器实测。",action:"设置浏览器"))
        items.append(.init(id:"timezone",title:"时区信息（可选）",state:.notRequired,detail:timezoneDetail+"。不要求与出口时区一致，也不影响本准备项。",action:"查看时区设置"))
        let report=PreparationPolicy.report(doctorReports,profileID:selectedProfile?.id,generation:guardStatus.generation,now:now)
        items.append(.init(id:"check",title:"当前连接的安全检查",state:PreparationPolicy.reportState(report),detail:report.map{"最近检查：\($0.passed)项通过、\($0.problems)项需关注、\($0.unknown)项未检测、\($0.informational)项信息。报告\($0.id)"} ?? "没有当前出口与连接会话15分钟内的完整常规检查。旧会话、历史版本和缺少上下文的报告不会作为当前通过证据。",action:"运行与查看检查"))
        return items
    }
}
