import Foundation

/// Runs inside one administrator-authorized helper invocation. Never executes
/// the requested mutation when installation or identity verification fails.
enum ServiceControlPreparation {
    static func run(identity:ServiceComponentIdentity,status:()throws->[String:Any]?,install:()throws->Void,control:()throws->Void)throws {
        if try identity.requiresInstall(try status()) {
            try install()
            guard try !identity.requiresInstall(try status()) else {
                throw ChengluError.message("后台组件尚未与当前应用一致，未执行连接操作。")
            }
        }
        try control()
    }
}
