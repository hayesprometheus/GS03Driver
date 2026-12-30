import CoreAudio
import Foundation
import IOKit

struct AudioDevice: Equatable {
    let id: UInt32
    let uid: String
    let name: String
    let transport: UInt32
    var sampleRate: Double?
    var alive = true
    var isDefaultOutput = false
    var isBlackHole: Bool { uid.lowercased() == "blackhole2ch_uid" }
}

/// 一次设备扫描：所有带输出的 CoreAudio 设备，以及 USB 总线上的 GS03 数量。
struct Scan {
    let devices: [AudioDevice]
    let gs03Count: Int
    var defaultOutput: AudioDevice? { devices.first { $0.isDefaultOutput } }
}

enum Destination: String, CaseIterable, Codable {
    case jack, gs03

    var label: String { self == .jack ? "Mac mini 耳机孔" : "GS03 声卡" }

    /// 耳机插在这里时对应的系统输出设备。无法唯一确定时返回 nil。
    func device(in scan: Scan) -> AudioDevice? {
        switch self {
        case .gs03:
            let found = scan.devices.filter {
                $0.transport == kAudioDeviceTransportTypeUSB
                    && ($0.name.localizedCaseInsensitiveContains("GS03") || $0.uid.localizedCaseInsensitiveContains("GS03"))
            }
            return scan.gs03Count == 1 && found.count == 1 && found[0].alive ? found[0] : nil
        case .jack:
            let found = scan.devices.filter(Self.isHeadphoneJack)
            return found.count == 1 ? found[0] : nil
        }
    }

    static func isHeadphoneJack(_ d: AudioDevice) -> Bool {
        guard d.transport == kAudioDeviceTransportTypeBuiltIn, d.alive else { return false }
        let name = d.name.lowercased()
        if ["speaker", "扬声器", "揚聲器"].contains(where: name.contains) { return false }
        if ["headphone", "耳机", "耳機"].contains(where: name.contains) { return true }
        let streams = HAL.array(d.id, kAudioDevicePropertyStreams, initial: UInt32(0), scope: kAudioDevicePropertyScopeOutput)
        if streams.contains(where: { HAL.scalar($0, kAudioStreamPropertyTerminalType, initial: UInt32(0)) == kAudioStreamTerminalTypeHeadphones }) {
            return true
        }
        return HAL.scalar(d.id, kAudioDevicePropertyDataSource, initial: UInt32(0), scope: kAudioDevicePropertyScopeOutput)
            == kAudioStreamTerminalTypeHeadphones
    }
}

/// 开启所需的设备：内部声音通道 BlackHole，以及（耳机孔模式下）耳机输出。
struct Route: Equatable {
    let input: UInt32
    var output: UInt32 = 0

    static func detect(_ scan: Scan, _ destination: Destination) -> (Route?, problem: String) {
        let holes = scan.devices.filter(\.isBlackHole)
        guard holes.count == 1, let hole = holes.first, hole.alive else { return (nil, "缺少内部声音通道 BlackHole 2ch，请先安装") }
        guard hole.sampleRate == 48000 else {
            return (nil, "请在「音频 MIDI 设置」把内部声音通道 BlackHole 2ch 改为 48000 Hz（当前 \(Int(hole.sampleRate ?? 0))）")
        }
        if destination == .jack {
            guard let jack = destination.device(in: scan) else { return (nil, "请把耳机插入 Mac mini 耳机孔") }
            return (Route(input: hole.id, output: jack.id), "")
        }
        guard scan.gs03Count == 1 else { return (nil, "请连接一块 GS03（当前找到 \(scan.gs03Count) 块）") }
        return (Route(input: hole.id), "")
    }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func scalar<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T,
                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var a = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    private static func set<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = address(selector, scope)
        return withUnsafeBytes(of: value) {
            AudioObjectSetPropertyData(id, &a, 0, nil, UInt32($0.count), $0.baseAddress!)
        } == noErr
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector, kAudioObjectPropertyScopeGlobal)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var result: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static func array<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [T] {
        var a = address(selector, scope)
        var size: UInt32 = 0
        let stride = MemoryLayout<T>.stride
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0, size <= 1_000_000, Int(size) % stride == 0 else { return [] }
        var values = Array(repeating: initial, count: Int(size) / stride)
        let status = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr, Int(size) <= values.count * stride else { return [] }
        return Array(values.prefix(Int(size) / stride))
    }

    static func volumeDB(_ id: AudioObjectID) -> Double? {
        guard let v = scalar(id, kAudioDevicePropertyVolumeDecibels, initial: Float32(0), scope: kAudioDevicePropertyScopeOutput),
              v.isFinite else { return nil }
        return Double(v)
    }

    @discardableResult static func setVolumeDB(_ id: AudioObjectID, _ db: Double) -> Bool {
        set(id, kAudioDevicePropertyVolumeDecibels, Float32(max(-64, min(0, db))), scope: kAudioDevicePropertyScopeOutput)
    }

    @discardableResult static func unmute(_ id: AudioObjectID) -> Bool {
        set(id, kAudioDevicePropertyMute, UInt32(0), scope: kAudioDevicePropertyScopeOutput)
    }

    static func setDefaultOutput(_ id: AudioObjectID) -> Bool {
        set(system, kAudioHardwarePropertyDefaultOutputDevice, id)
    }

    private static func gs03Count() -> Int {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        var count = 0
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { return count }
            defer { IOObjectRelease(service) }
            func number(_ key: String) -> Int? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            }
            if number("idVendor") == 0x2d99 && number("idProduct") == 0x0028 { count += 1 }
        }
    }

    static func scan() -> Scan {
        let ids = array(system, kAudioHardwarePropertyDevices, initial: AudioObjectID(0))
        let defaultID = scalar(system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0))
        let devices = ids.compactMap { id -> AudioDevice? in
            guard !array(id, kAudioDevicePropertyStreams, initial: AudioStreamID(0), scope: kAudioDevicePropertyScopeOutput).isEmpty,
                  let name = string(id, kAudioObjectPropertyName),
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return AudioDevice(
                id: id, uid: uid, name: name,
                transport: scalar(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0,
                sampleRate: scalar(id, kAudioDevicePropertyNominalSampleRate, initial: Double(0)),
                alive: scalar(id, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) != 0,
                isDefaultOutput: id == defaultID)
        }
        return Scan(devices: devices, gs03Count: gs03Count())
    }
}
