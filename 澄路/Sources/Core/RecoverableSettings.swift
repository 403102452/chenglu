import Foundation

/// Per-file recovery. An unreadable index must never become a writable empty list.
final class RecoverableSettings<Value: Codable> {
    let url: URL
    var backupURL: URL { url.appendingPathExtension("last-good") }
    private let validate: (Value) -> Bool
    private var expected: Data?
    private(set) var writable = false
    private(set) var warning: String?

    init(_ url: URL, validate: @escaping (Value) -> Bool = { _ in true }) {
        self.url = url; self.validate = validate
    }

    private func read(_ path: URL) throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: path.path) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 4_194_304 else {
            throw ChengluError.message("设置文件类型或大小异常，原文件已保留。")
        }
        return try Data(contentsOf: path)
    }

    private func decode(_ data: Data) throws -> Value {
        let value = try JSONDecoder().decode(Value.self, from: data)
        guard validate(value) else { throw ChengluError.message("设置内容无效。") }
        return value
    }

    /// Missing new installations may use defaults; damaged indexes require a valid backup.
    func load(defaultValue: Value, allowMissing: Bool = true, allowDamagedDefault: Bool = true) -> Value? {
        writable = false; warning = nil
        do {
            let original = try read(url)
            expected = original
            if let original, let value = try? decode(original) {
                // Seed a recovery copy for pre-upgrade installs, without changing primary bytes.
                try writeBackup(original)
                writable = true
                return value
            }
            if let original {
                let damaged = url.appendingPathExtension("damaged-" + UUID().uuidString)
                try PrivateFiles.write(original, to: damaged)
                warning = "\(url.lastPathComponent) 损坏，已保留独立副本。"
            }
            if let backup = try read(backupURL), let value = try? decode(backup) {
                try PrivateFiles.write(backup, to: url)
                expected = backup; writable = true
                warning = "\(url.lastPathComponent) 已从最近有效备份恢复。原节点文件与账户数据未改动。"
                return value
            }
            guard original == nil ? allowMissing : allowDamagedDefault else {
                warning = "\(url.lastPathComponent) 无有效备份，已锁定节点修改。节点文件及账户数据仍保留；修复索引后重新打开客户端。"
                return nil
            }
            guard validate(defaultValue) else { throw ChengluError.message("默认设置无效。") }
            writable = true
            if original != nil {
                try save(defaultValue)
                warning = "\(url.lastPathComponent) 损坏副本已保留，偏好已恢复默认；节点和账户不受影响。"
            }
            return defaultValue
        } catch {
            writable = false
            warning = "\(url.lastPathComponent) 无法安全读取或备份，已禁止覆盖。请检查文件权限与磁盘空间后重启。"
            return nil
        }
    }

    private func writeBackup(_ data: Data) throws {
        // Reject symlinks/directories instead of replacing an unexpected backup target.
        _ = try read(backupURL)
        try PrivateFiles.write(data, to: backupURL)
    }

    func requireUnchanged() throws {
        guard writable else { throw ChengluError.message(warning ?? "本地设置尚未安全加载，不能保存。") }
        do {
            guard try read(url) == expected else {
                throw ChengluError.message("设置文件已被其他进程修改，请重新打开客户端再操作。")
            }
        } catch {
            writable = false
            warning = "\(url.lastPathComponent) 已变化或无法读取，已停止覆盖；请重启客户端重新加载。"
            throw error
        }
    }

    func save(_ value: Value) throws {
        try requireUnchanged()
        guard validate(value) else { throw ChengluError.message("设置内容无效，未保存。") }
        let data = try JSONEncoder().encode(value)
        try PrivateFiles.write(data, to: url)
        expected = data
        do { try writeBackup(data) }
        catch {
            writable = false
            warning = "\(url.lastPathComponent) 已保存，但恢复备份写入失败；继续修改前请检查磁盘并重启。"
            throw error
        }
    }
}

enum SettingsValidation {
    static func preferences(_ value: Preferences) -> Bool {
        (1024...65535).contains(value.mixedPort) && (1024...65535).contains(value.controllerPort)
        && value.mixedPort != value.controllerPort && ["system", "light", "dark"].contains(value.appearance)
    }
    static func profiles(_ value: [Profile]) -> Bool {
        Set(value.map(\.id)).count == value.count && value.allSatisfy { !$0.name.isEmpty && $0.updatedAt.timeIntervalSince1970.isFinite }
    }
}
