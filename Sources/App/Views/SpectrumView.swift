import SwiftUI

/// 前 10 个值为处理前、后 10 个为处理后的各频段电平（dBFS）。
@MainActor final class Levels: ObservableObject {
    private static let silence = [Float](repeating: -120, count: 20)
    @Published var db = silence
    private(set) var peaks = silence
    private var hold = [Int](repeating: 0, count: 20)
    private(set) var meter = Monitor()
    private(set) var clipTicks = 0
    private(set) var limitTicks = 0
    private(set) var stats = Snapshot()

    func clear() {
        meter = Monitor()
        stats = Snapshot()
        peaks = Self.silence
        clipTicks = 0
        limitTicks = 0
        db = Self.silence
    }

    func update(_ engine: OpaquePointer) {
        meter = bridge_monitor(engine)
        stats = bridge_stats(engine)
        clipTicks = meter.clipped != 0 ? 15 : max(0, clipTicks - 1)
        limitTicks = meter.limited != 0 ? 10 : max(0, limitTicks - 1)
        var values = Self.silence
        if bridge_spectrum(engine, &values) == 0 { values = db }
        for i in values.indices {
            values[i] = max(values[i], db[i] - 7)
            if values[i] >= peaks[i] {
                peaks[i] = values[i]
                hold[i] = 6
            } else if hold[i] > 0 {
                hold[i] -= 1
            } else {
                peaks[i] = max(values[i], peaks[i] - 3)
            }
        }
        db = values
    }
}

struct SpectrumView: View {
    @ObservedObject var levels: Levels
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: compact ? 8 : 12) {
            HStack(spacing: 14) {
                Label {
                    Text("实时频谱").font(.system(size: 13, weight: .semibold))
                } icon: {
                    Image(systemName: "waveform").foregroundStyle(Color.studioMint)
                }
                Spacer()
                legend("处理前", color: .studioBlue)
                legend("处理后", color: .studioMint)
            }
            plot
            if !compact {
                HStack(spacing: 12) {
                    channel("L", levels.meter.left)
                    channel("R", levels.meter.right)
                    indicator("削波", active: levels.clipTicks > 0, color: .red)
                        .help("输入超过数字满幅时亮起")
                    indicator("限幅", active: levels.limitTicks > 0, color: .orange)
                        .help("前视限幅器正在降低峰值")
                }
                .help("左右声道峰值（dBFS），在限幅后、音量和静音之前测量")
                HStack(spacing: 14) {
                    if levels.meter.rate > 0 {
                        Text("\(Int(levels.meter.rate) / 1000) kHz")
                        Text(String(format: "缓冲 %.1f ms", levels.meter.queuedMs))
                            .frame(width: 85, alignment: .leading)
                            .help("当前环形缓冲排队时间")
                        Text("断流 \(levels.stats.breaks)")
                        Text("USB 异常 \(levels.stats.usbIssues)")
                    } else {
                        Text("等待音频输入")
                    }
                    Spacer()
                    Text("峰值 · dBFS")
                }.lineLimit(1).frame(height: 15).foregroundStyle(Color.studioMuted)
            }
        }
        .font(.system(size: 11)).monospacedDigit()
        .padding(.horizontal, compact ? 12 : 18).frame(height: compact ? 130 : 236)
        .studioSurface()
    }

    private func legend(_ name: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(name).foregroundStyle(Color.studioMuted)
        }
    }

    private func indicator(_ name: String, active: Bool, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(active ? color : Color.studioTrack).frame(width: 6, height: 6)
            Text(name).foregroundStyle(active ? color : Color.studioMuted)
        }
    }

    private var plot: some View {
        let height: CGFloat = compact ? 60 : 96
        return HStack(alignment: .top, spacing: 6) {
            if !compact {
                ZStack(alignment: .topTrailing) {
                    ForEach(0...4, id: \.self) { i in
                        Text("\(-20 * i)").font(.system(size: 10, design: .monospaced))
                            .offset(y: CGFloat(i) * height / 4 - 6)
                    }
                }
                .frame(width: 22, height: height, alignment: .topTrailing)
            }
            HStack(spacing: 0) {
                ForEach(bandLabels.indices, id: \.self) { i in
                    VStack(spacing: 6) {
                        HStack(alignment: .bottom, spacing: 3) {
                            bar(i, .studioBlue)
                            bar(i + 10, .studioMint)
                        }
                        .frame(height: height)
                        .padding(.horizontal, compact ? 3 : 9)
                        Text(bandLabels[i])
                    }.frame(maxWidth: .infinity)
                }
            }
            .background(alignment: .top) {
                Canvas { context, size in
                    for i in 0...4 {
                        let y = height * CGFloat(i) / 4
                        var grid = Path()
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(grid, with: .color(.white.opacity(0.11)),
                                       style: StrokeStyle(lineWidth: 1, dash: i == 4 ? [] : [3, 4]))
                    }
                }
            }
        }
        .foregroundStyle(Color.studioMuted)
        .padding(.vertical, compact ? 2 : 8)
        .animation(reduceMotion ? nil : .linear(duration: 0.095), value: levels.db)
    }

    private func bar(_ index: Int, _ color: Color) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let level = CGFloat(min(1, max(0, (levels.db[index] + 80) / 80)))
            let peak = CGFloat(min(1, max(0, (levels.peaks[index] + 80) / 80)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.045))
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [color, color.opacity(0.32)], startPoint: .top, endPoint: .bottom))
                    .frame(height: height * level)
                Rectangle().fill(color).frame(height: 2).offset(y: -max(0, height * peak - 2))
                    .opacity(peak > 0 ? 1 : 0)
            }.frame(height: height, alignment: .bottom)
        }
    }

    private func channel(_ label: String, _ db: Double) -> some View {
        let active = levels.meter.rate > 0 && db > -100
        return HStack(spacing: 5) {
            Text(label).fontWeight(.semibold)
            GeometryReader { geometry in
                Capsule().fill(Color.studioTrack)
                Capsule().fill(db > -3 ? Color.orange : .studioMint)
                    .frame(width: geometry.size.width * (active ? max(0, min(1, (db + 60) / 60)) : 0))
            }.frame(height: 5)
            Text(active ? String(format: "%.1f", db) : "−∞").frame(width: 39, alignment: .trailing)
        }
    }
}
