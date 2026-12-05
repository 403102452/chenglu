import Foundation
import Combine

@MainActor final class ManagedNetworkModel:ObservableObject {
    struct Identity:Equatable {let deviceID:String;let keyPEM:String;let mode:String}
    struct Dependencies {
        let start:()async->Void
        let identity:()throws->Identity
        let request:(String,[String:Any])async throws->Data
        var now:()->Date={Date()}
    }
    @Published private(set) var feed:NetworkStatusFeed?
    @Published private(set) var loading=false
    @Published private(set) var issue=""
    private let dependencies:Dependencies
    private var generation=UUID()
    init(dependencies:Dependencies){self.dependencies=dependencies}
    func refresh()async {
        guard !loading else{return};loading=true;issue=""
        let current=UUID();generation=current
        defer{if generation==current{loading=false}}
        do {
            await dependencies.start()
            guard generation==current,!Task.isCancelled else{return}
            let identity=try dependencies.identity(),nonce=UUID().uuidString.lowercased()
            let data=try await dependencies.request(identity.deviceID,["nonce":nonce])
            guard generation==current,!Task.isCancelled else{return}
            guard try dependencies.identity()==identity else{throw ChengluError.message("设备绑定已变化。")}
            let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:data)
            feed=try NetworkStatusFeed.verify(envelope,keyPEM:identity.keyPEM,deviceID:identity.deviceID,nonce:nonce,expectedMode:identity.mode,now:dependencies.now())
        }catch{
            guard generation==current,!Task.isCancelled else{return}
            feed=nil;issue="无法核验本机自营网络状态。请检查设备绑定、授权及业务服务；当前用量与执行状态未知。"
        }
    }
    func cancel(){generation=UUID();loading=false;feed=nil;issue=""}
}
