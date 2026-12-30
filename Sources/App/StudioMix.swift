import Foundation

enum SpaceMode: Int, CaseIterable, Codable {
    case off, game, cinema
    var label: String { ["关闭", "游戏定位", "影院环绕"][rawValue] }
}

struct PeakBand: Codable, Equatable {
    var hz: Double
    var q = 1.0
    var gain = 0.0

    var valid: Bool { (20...20000).contains(hz) && (0.3...8).contains(q) && abs(gain) <= 6 }
}

struct StudioMix: Codable, Equatable {
    static let neutral = Array(repeating: 0.0, count: 10)
    static let defaults = [PeakBand(hz: 90), PeakBand(hz: 1500), PeakBand(hz: 6500)]
    var bands = defaults
    var space = SpaceMode.off
    var dynamicBass = false
    var split = false
    var smart = true
    var left = neutral
    var right = neutral
    var target = neutral
    var measured: [[Double]]?
    var correction = true

    var valid: Bool {
        guard bands.count == 3, bands.allSatisfy(\.valid), measured == nil || measured?.count == 2 else { return false }
        return [left, right, target].allSatisfy { $0.count == 10 && $0.allSatisfy { abs($0) <= 6 } }
            && (measured ?? []).allSatisfy { $0.count == 10 && $0.allSatisfy { $0.isFinite && abs($0) <= 400 } }
    }

    // 按左右耳共同的 1 kHz 基准保留声道差异。每段限制在 ±6 dB。
    mutating func generate() {
        let pair = measured ?? [Self.neutral, Self.neutral]
        let ref = (pair[0][5] + pair[1][5]) / 2
        func gains(_ measured: [Double]) -> [Double] {
            target.indices.map { min(6, max(-6, target[$0] - measured[$0] + ref)) }
        }
        left = gains(pair[0])
        right = gains(pair[1])
        correction = true
    }

    enum ImportError: LocalizedError {
        case format, range
        var errorDescription: String? {
            switch self {
            case .format: return "请使用 Hz、左耳 dB、右耳 dB 三列或 Hz、dB 两列，频率不能重复。"
            case .range: return "频响数据需覆盖 31 Hz 至 16 kHz。"
            }
        }
    }

    static func parse(_ text: String) throws -> [[Double]] {
        var rows = [[Double]]()
        var header = true
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let cells = trimmed.contains(",") ? trimmed.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                : trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            if header && Double(cells[0]) == nil {
                header = false
                continue
            }
            header = false
            let row = cells.compactMap(Double.init)
            guard row.count == cells.count, [2, 3].contains(row.count), row.count == (rows.first?.count ?? row.count),
                  row[0].isFinite, row[0] > 0, row.dropFirst().allSatisfy({ abs($0) <= 400 }) else { throw ImportError.format }
            rows.append(row)
        }
        rows.sort { $0[0] < $1[0] }
        guard let first = rows.first, let last = rows.last, first[0] <= 31, last[0] >= 16000 else { throw ImportError.range }
        for i in 1..<rows.count where rows[i][0] == rows[i-1][0] { throw ImportError.format }
        return [1, first.count - 1].map { channel in
            Tuning.hz.map { hz in
                let f = Double(hz)
                let index = rows.firstIndex { $0[0] >= f } ?? rows.count - 1
                if index == 0 { return first[channel] }
                let a = rows[index-1], b = rows[index]
                let ratio = (log(f) - log(a[0])) / (log(b[0]) - log(a[0]))
                return a[channel] + (b[channel] - a[channel]) * ratio
            }
        }
    }
}
