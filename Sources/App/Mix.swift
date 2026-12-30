import Foundation

enum Profile: String, CaseIterable {
    case music = "音乐+", air = "通透", stage = "宽声场", voice = "人声", bass = "低音", film = "电影", flat = "平直"

    case hifi = "Hi-Fi 原音", clear = "人声通透", pop = "流行音乐", classical = "古典音乐", deep = "深沉低音"
    case fps = "FPS 脚步", surround = "影院环绕", night = "深夜模式", soft = "长时间聆听"

    static let scenes: [Profile] = [.hifi, .clear, .pop, .classical, .deep, .fps, .surround, .night, .soft]
    static let original = allCases.filter { !scenes.contains($0) }

    /// 10 段均衡，31 Hz 到 16 kHz，单位 dB。
    var gains: [Double] {
        switch self {
        case .music: return [4, 5, 3, 0, -2, -1, 1, 3, 4, 2]
        case .air: return [0, 0, -1, -2, -2, 0, 2, 4, 5, 3]
        case .stage: return [2, 3, 1, 0, -1, 0, 1, 2, 2, 1]
        case .voice: return [-3, -3, -2, -1, 0, 1, 3, 2, 0, -1]
        case .bass: return [6, 6, 5, 2, -1, -1, 0, 0, 0, 0]
        case .film: return [2, 3, 1, 0, -1, 1, 2, 1, 1, 0]
        case .hifi: return [1, 2, 1, 0, 0, 0, 1, 1, 1, 0]
        case .clear: return [-2, -2, -1, -1, 0, 1, 2, 1, 0, 0]
        case .pop: return [2, 3, 1, 0, -1, 0, 1, 2, 1, 1]
        case .classical: return [1, 1, 0, 0, 0, 0, 0, 1, 1, 1]
        case .deep: return [4, 3, 1, -1, 0, 0, 0, 1, 0, 0]
        case .fps: return [-5, -4, -3, -1, 0, 1, 3, 2, 1, 0]
        case .surround: return [3, 2, 1, -1, 0, 1, 2, 1, 0, 1]
        case .night: return [0, 1, 0, 0, 0, 1, 1, 0, -1, -1]
        case .soft: return [1, 1, 0, 0, 0, 0, 0, -1, -2, -1]
        case .flat: return Array(repeating: 0, count: 10)
        }
    }

    var width: Double {
        switch self {
        case .hifi, .pop: return 10
        case .classical: return 20
        case .surround: return 35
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
    var cal: [Double]?                              // 旧版听测（双耳共用）的 GM550 校正，10 段 dB
    var ears: [[Double]]?                           // 左右耳分别听测的校正；有值时代替 cal
    var calOn = true
    var advanced: StudioMix?
    var studio: StudioMix {
        get { advanced ?? StudioMix() }
        set { advanced = newValue }
    }

    /// 实际生效的校正：左耳、右耳各 10 段。
    var activeCalibration: [[Double]] {
        guard calOn else { return [StudioMix.neutral, StudioMix.neutral] }
        return ears ?? [cal ?? StudioMix.neutral, cal ?? StudioMix.neutral]
    }

    mutating func select(_ p: Profile) {
        let scene = Profile.scenes.contains(p)
        if scene || (Profile(rawValue: title).map(Profile.scenes.contains) ?? false) {
            studio.bands = StudioMix.defaults
            studio.space = p == .fps ? .game : p == .surround ? .cinema : .off
            studio.dynamicBass = [.deep, .fps, .surround, .night, .pop].contains(p)
            studio.split = scene
            studio.smart = true
            compress = p == .night
            loud = !scene || p == .night
            cross = !scene || [.hifi, .soft].contains(p)
            crossAmount = scene ? 20 : 50
        }
        gains = p.gains
        title = p.rawValue
        width = p.width
        pan = 0
        wet = true
    }

    var valid: Bool {
        studio.valid && gains.count == 10 && gains.allSatisfy { abs($0) <= 6 } && abs(width) <= 100 && abs(pan) <= 100
            && (0...100).contains(crossAmount) && (cal.map { $0.count == 10 && $0.allSatisfy { abs($0) <= 6 } } ?? true)
            && (ears.map { $0.count == 2 && $0.allSatisfy { $0.count == 10 && $0.allSatisfy { abs($0) <= 6 } } } ?? true)
    }

    func apply(_ engine: OpaquePointer, volume: Double) {
        bridge_begin_mix(engine)
        let tuned = activeCalibration
        bridge_calibration(engine, tuned[0].map(Float.init), tuned[1].map(Float.init))
        let options = studio
        var level = volume
        if options.smart {
            let bass = (0..<3).map { i in
                let left = tuned[0][i] + (options.correction ? options.left[i] : 0)
                let right = tuned[1][i] + (options.correction ? options.right[i] : 0)
                return gains[i] + max(left, right)
            }.max() ?? 0
            let boost = options.bands.filter { $0.hz < 180 }.reduce(0.0) { $0 + max(0, $1.gain) }
            let budget = max(0, 6 - max(0, bass + boost))
            level = max(volume, -5 - budget / 0.35)
        }
        bridge_loudness(engine, loud ? 1 : 0, level)
        bridge_eq(engine, gains.map(Float.init))
        let feed = cross && options.space == .off ? Int32(crossAmount) : 0
        bridge_fx(engine, wet ? 1 : 0, Int32(width), Int32(pan), compress ? 1 : 0, feed)
        let params = options.bands.flatMap { [$0.hz, $0.q, $0.gain] }
        let ears = options.correction ? options.left + options.right : Array(repeating: 0.0, count: 20)
        bridge_studio(engine, params.map(Float.init), ears.map(Float.init), options.dynamicBass ? 1 : 0,
                      options.split ? 1 : 0, Int32(options.space.rawValue))
    }
}
