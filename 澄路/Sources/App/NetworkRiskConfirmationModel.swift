import Foundation
import Combine

/// The real confirmation flow, with process effects injected for isolated tests.
/// A process discovered after the reviewed snapshot is never silently signalled.
@MainActor
final class NetworkRiskConfirmationModel:ObservableObject {
    struct Dependencies {
        var list:() async throws->[ManagedProcess]
        var requestExit:(ManagedProcess) async throws->Void
        var state:(ManagedProcess) async->ManagedProcesses.RunningState
        var sleep:() async throws->Void
        var now:()->TimeInterval
        static var live:Self {Self(
            list:{try await Task.detached{try ManagedProcesses.list()}.value},
            requestExit:{target in try await Task.detached{try ManagedProcesses.requestExit(target)}.value},
            state:{target in await Task.detached{ManagedProcesses.state(target)}.value},
            sleep:{try await Task.sleep(nanoseconds:100_000_000)},
            now:{CaptivePolicy.continuousSeconds()})}
    }
    @Published private(set) var processes:[ManagedProcess]=[]
    @Published var selected:Set<String>=[]
    @Published private(set) var busy=false
    @Published private(set) var ready=false
    @Published private(set) var detail="正在检查当前用户的 Claude 进程…"
    private let dependencies:Dependencies
    init(dependencies:Dependencies = .live){self.dependencies=dependencies}

    private func accept(_ current:[ManagedProcess]) {
        let known=processes
        // Retain explicit opt-outs, but default newly discovered desktop/Cowork
        // to selected. Even a reused PID must be reviewed as a new identity.
        selected=Set(current.filter{p in known.contains(p) ? selected.contains(p.id):NetworkRiskAction.defaultsToExit(p.kind)}.map(\.id))
        processes=current;ready=true
    }
    func refresh() async {
        guard !busy else{return};busy=true;defer{busy=false}
        do {
            let list=try await dependencies.list();try Task.checkCancellation()
            accept(list)
            detail=list.isEmpty ? "未发现可识别的 Claude 进程；未知安装方式请手动退出。":"已按当前用户和进程启动身份分组。确认前会再次检查。"
        }catch{ready=false;detail="无法确认运行进程，防护保持不变。请重试："+error.localizedDescription}
    }
    /// Returns true only after the reviewed process choices pass both scans.
    /// The caller then executes the already-confirmed network action.
    func confirm() async->Bool {
        guard ready,!busy else{return false};busy=true;defer{busy=false}
        do {
            let current=try await dependencies.list();try Task.checkCancellation()
            let newlyFound=current.contains{!processes.contains($0)}
            accept(current)
            if newlyFound {detail="检测到新启动或身份变化的 Claude 进程。防护保持不变，请核对列表后重新确认。";return false}
            let targets=current.filter{selected.contains($0.id)}
            for target in targets {
                try Task.checkCancellation()
                switch await dependencies.state(target) {
                case .ended:continue
                case .unknown:detail="无法确认所选进程身份，防护保持不变。请刷新后重试。";return false
                case .running:try await dependencies.requestExit(target)
                }
            }
            let deadline=dependencies.now()+3
            while true {
                try Task.checkCancellation()
                var running=false
                for target in targets {
                    switch await dependencies.state(target) {
                    case .ended:break
                    case .running:running=true
                    case .unknown:detail="退出请求后无法确认进程状态，防护保持不变。请刷新后重试。";return false
                    }
                }
                if !running{break}
                if dependencies.now()>=deadline{detail="部分所选进程仍在运行，防护保持不变。请在原应用退出后重试，或明确取消勾选。";return false}
                try await dependencies.sleep()
            }
            let after=try await dependencies.list();try Task.checkCancellation()
            let restarted=after.contains{!current.contains($0)}
            let remained=after.contains{targets.contains($0)}
            accept(after)
            if restarted{detail="退出期间发现新启动或重启的 Claude 进程。防护保持不变，请重新核对并确认。";return false}
            if remained{detail="所选进程仍出现在运行列表中，防护保持不变。请刷新后重试。";return false}
            return true
        }catch{
            ready=false;detail="无法完成进程复核，防护保持不变。请重试："+error.localizedDescription
            return false
        }
    }
}
