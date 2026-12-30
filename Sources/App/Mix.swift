import Foundation

enum Profile: String, CaseIterable {
    case music = "音乐+", air = "通透", stage = "宽声场", voice = "人声", bass = "低音", film = "电影", flat = "平直"

    /// 10 段均衡，31 Hz 到 16 kHz，单位 dB。
    var gains: [Double] {
        switch self {
        case .music: return [4, 5, 3, 0, -2, -1, 1, 3, 4, 2]
        case .air: return [0, 0, -1, -2, -2, 0, 2, 4, 5, 3]
        case .stage: return [2, 3, 1, 0, -1, 0, 1, 2, 2, 1]
        case .voice: return [-3, -3, -2, -1, 0, 1, 3, 2, 0, -1]
        case .bass: return [6, 6, 5, 2, -1, -1, 0, 0, 0, 0]
        case .film: return [2, 3, 1, 0, -1, 1, 2, 1, 1, 0]
        case .flat: return Array(repeating: 0, count: 10)
        }
    }

    var width: Double {
        switch self {
        case .music: return 30
        case .film: return 55
        case .stage: return 80
        case .air: return 15
        default: return 0
        }
    }
}

/// 音效设置。wet 为 false 时是「A 原声」。
struct Mix: Codable, Equatable {
    var gains = Profile.music.gains
    var wet = false, compress = false
    var width = 30.0, pan = 0.0
    var title = Profile.music.rawValue
    var loud = true                                 // 小音量响度补偿
    var cross = true, crossAmount = 50.0            // 交叉馈送
    var cal: [Double]?                              // 听测得到的 GM550 校正，10 段 dB
    var calOn = true

    mutating func select(_ p: Profile) {
        gains = p.gains
        title = p.rawValue
        width = p.width
        pan = 0
        wet = true
    }

    var valid: Bool {
        gains.count == 10 && gains.allSatisfy { abs($0) <= 6 } && abs(width) <= 100 && abs(pan) <= 100
            && (0...100).contains(crossAmount) && (cal.map { $0.count == 10 && $0.allSatisfy { abs($0) <= 6 } } ?? true)
    }

    func apply(_ engine: OpaquePointer, volume: Double) {
        bridge_calibration(engine, (calOn ? cal : nil)?.map(Float.init) ?? [Float](repeating: 0, count: 10))
        bridge_loudness(engine, loud ? 1 : 0, volume)
        bridge_eq(engine, gains.map(Float.init))
        bridge_fx(engine, wet ? 1 : 0, Int32(width), Int32(pan), compress ? 1 : 0, cross ? Int32(crossAmount) : 0)
    }
}

/// 听测校正：逐段把测试音调到与 1 kHz 参考音一样响，再减去人耳本身的等响曲线，剩下的就是耳机的偏差。
struct Tuning: Equatable {
    static let bands = [1, 2, 3, 4, 6, 7, 8]
    static let hz = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let phon = 60.0, strength = 0.7, range = 10.0

    var step = 0
    var offsets = [Double](repeating: 0, count: bands.count)
    var band: Int { Self.bands[step] }
    var frequency: Int32 { Int32(Self.hz[band]) }
    var level: Double { bridge_equal_loudness(Int32(band), Self.phon) - Self.phon + offsets[step] }

    /// 听感有误差，只采用七成；31 Hz 与 16 kHz 难以听准，取相邻段的一半。
    var result: [Double] {
        var c = [Double](repeating: 0, count: 10)
        for (i, j) in Self.bands.enumerated() { c[j] = max(-6, min(6, offsets[i] * Self.strength)) }
        c[0] = c[1] / 2
        c[9] = c[8] / 2
        return c
    }
}
