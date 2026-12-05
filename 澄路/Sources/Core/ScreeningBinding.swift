import Foundation

enum ScreeningBinding {
    static let guidance = "尚未绑定本机设备，无法取得签名信誉报告。请到业务中心完成设备绑定；也可先运行“仅检测线路”确认订阅连通性。"
    static func deviceID(at file: URL) throws -> UUID {
        guard let data = try? Data(contentsOf: file),
              let text = String(data: data, encoding: .utf8),
              let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ChengluError.message(guidance)
        }
        return id
    }
}
