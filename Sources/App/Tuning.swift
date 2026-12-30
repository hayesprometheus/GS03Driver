import Foundation

/// 听测校正：逐段把测试音调到与 1 kHz 参考音一样响，再减去人耳本身的等响曲线，剩下的就是耳机的偏差。
/// 左右耳分开测，每段两遍取平均；第二遍顺序相反。两遍相差较大的频段再加测一次。
struct Tuning: Equatable {
    struct Step: Equatable {
        let ear, band: Int              // ear：0 左，1 右
        let shift: Double               // 起点故意偏离，且两遍方向相反，避免照着滑块位置作答
        var position = 0.0              // 滑块位置
        var offset: Double { max(-Tuning.range, min(Tuning.range, position - shift)) }
    }

    static let bands = [1, 2, 3, 4, 6, 7, 8]
    static let hz = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let phon = 60.0, strength = 0.7, range = 10.0, travel = 16.0
    static let disagreement = 3.0       // 两遍相差超过这么多 dB 就加测
    static let base = bands.count * 4

    private(set) var steps: [Step]
    private(set) var index = 0

    init() {
        let order = [0, 1].flatMap { ear in Self.bands.map { (ear, $0) } }
        let first = order.map { ear, band in
            Step(ear: ear, band: band, shift: Double.random(in: 3...6) * ((ear + band) % 2 == 0 ? 1 : -1))
        }
        let second = first.reversed().map { Step(ear: $0.ear, band: $0.band, shift: $0.shift > 0 ? -.random(in: 3...6) : .random(in: 3...6)) }
        steps = first + second
    }

    var current: Step { steps[index] }
    var position: Double {
        get { steps[index].position }
        set { steps[index].position = max(-Self.travel, min(Self.travel, newValue)) }
    }
    var frequency: Int32 { Int32(Self.hz[current.band]) }
    var level: Double { bridge_equal_loudness(Int32(current.band), Self.phon) - Self.phon + current.offset }
    var round: Int { index < Self.base / 2 ? 1 : index < Self.base ? 2 : 3 }

    func answers(_ ear: Int, _ band: Int) -> [Double] {
        steps.filter { $0.ear == ear && $0.band == band }.map(\.offset)
    }

    /// 前两遍不一致、需要加测的步骤。
    private var doubtful: [Step] {
        let half = Self.base / 2
        return steps[0..<half].filter { a in
            let b = steps[half..<Self.base].first { $0.ear == a.ear && $0.band == a.band }!
            return abs(a.offset - b.offset) > Self.disagreement
        }
    }
    var total: Int { index < Self.base ? Self.base + (index + 1 == Self.base ? doubtful.count : 0) : steps.count }
    var isLast: Bool { index + 1 >= total }

    mutating func next() {
        if index + 1 == Self.base {
            // 返回修改过前两遍时，加测名单可能变化；没变就保留已答的内容。
            let extra = doubtful
            if steps[Self.base...].map({ [$0.ear, $0.band] }) != extra.map({ [$0.ear, $0.band] }) {
                steps.removeLast(steps.count - Self.base)
                steps += extra.map { Step(ear: $0.ear, band: $0.band, shift: .random(in: 3...6) * (Bool.random() ? 1 : -1)) }
            }
        }
        if index + 1 < steps.count { index += 1 }
    }
    mutating func back() { if index > 0 { index -= 1 } }

    /// 单次作答的标准差（dB），越小说明越稳定。
    var spread: Double {
        var sum = 0.0, free = 0
        for ear in 0...1 {
            for band in Self.bands {
                let a = answers(ear, band), mean = a.reduce(0, +) / Double(a.count)
                sum += a.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
                free += a.count - 1
            }
        }
        return (sum / Double(max(1, free))).squareRoot()
    }

    /// 左、右耳各 10 段。听感有误差，只采用七成；左右差异若和听测误差差不多大就收窄，避免把误差当成偏差而拉偏声像。
    /// 31 Hz 与 16 kHz 难以听准，取相邻段的一半。
    var result: [[Double]] {
        let noise = spread * spread
        var c = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 2)
        for band in Self.bands {
            let a = [answers(0, band), answers(1, band)]
            let mean = a.map { $0.reduce(0, +) / Double($0.count) }
            let difference = mean[0] - mean[1]
            let error = noise * (1 / Double(a[0].count) + 1 / Double(a[1].count))
            let power = difference * difference
            let kept = power > 0 ? difference * power / (power + error) : 0
            for ear in 0...1 {
                let value = (mean[0] + mean[1]) / 2 + (ear == 0 ? kept : -kept) / 2
                c[ear][band] = max(-6, min(6, value * Self.strength))
            }
        }
        for ear in 0...1 {
            c[ear][0] = c[ear][1] / 2
            c[ear][9] = c[ear][8] / 2
        }
        return c
    }
}
