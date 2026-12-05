import Foundation

enum ScreeningBinding {
    static let guidance = "客户端尚未激活或授权凭据缺失，请输入商家提供的激活码；不需要单独绑定设备。"
    static func deviceID(at file: URL) throws -> UUID {
        guard let data = try? Data(contentsOf: file),
              let text = String(data: data, encoding: .utf8),
              let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ChengluError.message(guidance)
        }
        return id
    }
}
