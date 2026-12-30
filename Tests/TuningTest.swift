import Foundation

@main struct TuningTest {
    /// 模拟一位听者：真实偏差为 truth，每次作答带误差 noise。
    static func run(_ truth: [[Double]], noise: Double) -> Tuning {
        var t = Tuning()
        while true {
            let s = t.current
            t.position = truth[s.ear][s.band] + s.shift + .random(in: -1...1) * noise
            if t.isLast { return t }
            t.next()
        }
    }

    static func main() throws {
        var truth = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 2)
        truth[0][1] = 5; truth[1][1] = 5; truth[0][7] = 4; truth[1][7] = -4; truth[0][8] = -10; truth[1][8] = -10

        // 作答一致：两遍即结束，得到七成校正，左右差异完整保留
        let exact = run(truth, noise: 0)
        precondition(exact.steps.count == Tuning.base && exact.spread < 1e-9)
        for ear in 0...1 {
            for band in Tuning.bands {
                precondition(abs(exact.result[ear][band] - max(-6, truth[ear][band] * 0.7)) < 1e-6)
            }
            precondition(exact.result[ear][0] == exact.result[ear][1] / 2 && exact.result[ear][5] == 0)
        }
        // 每耳每段正好两遍，两遍起点方向相反
        for ear in 0...1 {
            for band in Tuning.bands {
                let s = exact.steps.filter { $0.ear == ear && $0.band == band }
                precondition(s.count == 2 && s[0].shift * s[1].shift < 0 && s.allSatisfy { abs($0.shift) >= 3 })
            }
        }

        // 某段两遍相差大：只加测这一段；返回改正后不再加测
        var t = Tuning()
        for i in 0..<Tuning.base {
            t.position = t.current.shift + (i == 0 ? 6 : 0)
            if i + 1 < Tuning.base { t.next() }
        }
        precondition(!t.isLast)
        t.next()
        precondition(t.round == 3 && t.steps.count == Tuning.base + 1 && t.isLast && t.current.ear == 0 && t.current.band == 1)
        t.position = t.current.shift + 3
        precondition(t.answers(0, 1).count == 3 && abs(t.answers(0, 1).reduce(0, +) / 3 - 3) < 1e-9)
        t.back()
        t.next()
        precondition(abs(t.current.offset - 3) < 1e-9)          // 名单没变，已答内容保留
        for _ in 0..<Tuning.base { t.back() }
        t.position = t.current.shift
        for _ in 1..<Tuning.base { t.next() }
        precondition(t.isLast)
        t.next()
        precondition(t.steps.count == Tuning.base)

        // 两耳实际相同、作答有误差：收窄后的左右差小于直接相减
        var raw = 0.0, kept = 0.0
        for _ in 0..<300 {
            let r = run([[Double]](repeating: [Double](repeating: 1, count: 10), count: 2), noise: 2)
            for band in Tuning.bands {
                let mean = [0, 1].map { ear in r.answers(ear, band).reduce(0, +) / Double(r.answers(ear, band).count) }
                raw += abs(mean[0] - mean[1]) * Tuning.strength
                kept += abs(r.result[0][band] - r.result[1][band])
            }
        }
        print(String(format: "两耳相同时的虚假左右差：平均 %.2f dB，收窄后 %.2f dB", raw / 2100, kept / 2100))
        precondition(kept < raw * 0.7)

        // 旧版设置（没有左右耳字段）仍能读取，且旧校正保留
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Mix(cal: [2, 4, 4, 0, 0, 0, 0, 0, -5, -2]))) as! [String: Any]
        precondition(fields["ears"] == nil)
        var mix = try JSONDecoder().decode(Mix.self, from: JSONSerialization.data(withJSONObject: fields))
        precondition(mix.valid && mix.activeCalibration[0] == mix.cal && mix.activeCalibration[1] == mix.cal)
        mix.ears = exact.result
        precondition(mix.valid && mix.activeCalibration == exact.result && mix.cal?[1] == 4)
        mix.select(.bass)
        precondition(mix.ears == exact.result)
        mix.ears = nil
        precondition(mix.activeCalibration[0][1] == 4)
        mix.calOn = false
        precondition(mix.activeCalibration.joined().allSatisfy { $0 == 0 })
        mix.ears = [[7]]
        precondition(!mix.valid)
        print("听测校正测试通过")
    }
}
