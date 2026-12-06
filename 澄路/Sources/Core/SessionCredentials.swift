import Foundation

/// Reuses credentials already read with the user's Keychain permission in this
/// process only. Entitlements are still verified by the server on every action.
/// Nothing in this cache is persisted or shared with another process.
final class SessionCredentials {
    private let lock=NSLock()
    private var values=[UUID:String]()
    func read(_ id:UUID,allowInteraction:Bool,load:()throws->String)throws->String {
        if allowInteraction{lock.lock()}else if !lock.try(){throw ChengluError.message("凭据授权正在处理中，请等待当前系统提示完成。")}
        defer{lock.unlock()}
        if let value=values[id]{return value}
        let value=try load();values[id]=value;return value
    }
    func write(_ value:String,for id:UUID,save:()throws->Void)throws {
        lock.lock();defer{lock.unlock()}
        try save();values[id]=value
    }
    func remove(_ id:UUID,delete:()->Void) {
        lock.lock();defer{lock.unlock()}
        values.removeValue(forKey:id);delete()
    }
}

enum CredentialReadWait:LocalizedError {
    case timedOut,pending
    var errorDescription:String? {
        "系统钥匙串仍在等待。请完成 macOS 授权提示后重试；若没有提示，请退出后重新打开澄路。已保存的绑定保留，无需重新输入激活码。"
    }
}

/// Security.framework calls cannot be cancelled. Bound the UI wait without
/// starting duplicate reads or allowing a late result to complete twice.
final class BoundedCredentialRead:@unchecked Sendable {
    private let lock=NSLock()
    private var pending=Set<UUID>()
    private func begin(_ id:UUID)->Bool {lock.lock();defer{lock.unlock()};return pending.insert(id).inserted}
    private func end(_ id:UUID){lock.lock();pending.remove(id);lock.unlock()}
    private final class Completion:@unchecked Sendable {
        let lock=NSLock()
        var continuation:CheckedContinuation<String,Error>?
        init(_ value:CheckedContinuation<String,Error>){continuation=value}
        func finish(_ result:Result<String,Error>){lock.lock();let value=continuation;continuation=nil;lock.unlock();value?.resume(with:result)}
    }
    func read(_ id:UUID,timeout:TimeInterval,load:@escaping @Sendable ()throws->String)async throws->String {
        guard begin(id) else{throw CredentialReadWait.pending}
        return try await withCheckedThrowingContinuation { continuation in
            let completion=Completion(continuation)
            DispatchQueue.global(qos:.userInitiated).async {
                let result=Result{try load()};self.end(id);completion.finish(result)
            }
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout){completion.finish(.failure(CredentialReadWait.timedOut))}
        }
    }
}
