import Foundation

/// 需要记住的设置。两种输出的响度不同，音量分别记住。
struct Preferences: Codable {
    var mix = Mix(wet: true)
    var destination = Destination.gs03
    var volumes = [String: Double]()
    var autoSwitch = true
    var ears: [[Double]]?           // 最近一次左右耳听测的结果，切回旧版校正后仍保留
}

/// ~/Library/Logs/GM550 Audio Studio.log：只记开启、关闭和错误。超过 256 KB 时重新开始。
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/GM550 Audio Studio.log")

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ text: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        if size == nil || size! > 256 * 1024 {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((stamp.string(from: Date()) + "  " + text + "\n").utf8))
    }
}
