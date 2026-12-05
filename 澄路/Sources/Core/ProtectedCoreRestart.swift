import Foundation

/// Daemon-only restart transaction. Effects are injected so failure ordering is
/// exercised without touching the test host's firewall, interfaces or processes.
enum ProtectedCoreRestart {
    static func run(block:()throws->Void,closeConnections:()throws->Void,clearStates:()throws->Void,stop:()throws->Void,interface:()throws->String,persist:(String)throws->Void,start:()throws->Void)throws {
        try block()
        try closeConnections()
        try clearStates()
        try stop()
        // Discover after removing the old TUN: its stale route must not pin the
        // replacement core to an interface that disappeared while blocked.
        let current=try interface()
        try persist(current)
        try start()
    }
}
