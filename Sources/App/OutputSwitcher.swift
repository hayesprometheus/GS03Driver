import CoreAudio
import Foundation

/// 开启时把系统声音输出切到 BlackHole，关闭时切回原来的设备。
/// 状态存在 UserDefaults 里，异常退出后下次启动仍能切回。
struct OutputSwitcher {
    let store: UserDefaults

    /// 是否还欠一次切回。
    var pending: Bool { store.bool(forKey: "took") }

    func remember(_ device: AudioDevice?) {
        guard let device, !device.isBlackHole, store.string(forKey: "lastOutput") != device.uid else { return }
        store.set(device.uid, forKey: "lastOutput")
    }

    /// 返回要记录的日志。
    func take(_ scan: Scan, input: UInt32) -> String? {
        store.set(true, forKey: "took")
        guard let current = scan.defaultOutput, !current.isBlackHole else { return nil }
        return HAL.setDefaultOutput(input)
            ? "系统声音输出：\(current.name) → BlackHole 2ch"
            : "无法自动切换系统声音输出，请在系统设置的声音输出里选择 BlackHole 2ch"
    }

    /// 只有系统输出仍是 BlackHole 时才切回，不覆盖用户自己的选择。
    /// last 为 false 时原设备没出现就返回 done=false，稍后再试。
    func restore(_ scan: Scan, headphones: String?, last: Bool) -> (done: Bool, message: String?) {
        guard pending else { return (true, nil) }
        guard scan.defaultOutput?.isBlackHole == true else {
            store.set(false, forKey: "took")
            return (true, nil)
        }
        let usable = scan.devices.filter { $0.alive && !$0.isBlackHole }
        guard let target = Self.target(usable, previous: store.string(forKey: "lastOutput"), headphones: headphones, last: last),
              HAL.setDefaultOutput(target.id) else { return (false, nil) }
        store.set(false, forKey: "took")
        return (true, "系统声音输出已切回 " + target.name)
    }

    /// 原设备不在时，优先退回耳机所在的设备，最后才用扬声器，避免突然外放。
    static func target(_ usable: [AudioDevice], previous: String?, headphones: String?, last: Bool) -> AudioDevice? {
        if let device = usable.first(where: { $0.uid == previous }) { return device }
        guard last || previous == nil else { return nil }
        return usable.first { $0.uid == headphones } ?? usable.first { $0.transport == kAudioDeviceTransportTypeBuiltIn }
    }
}
