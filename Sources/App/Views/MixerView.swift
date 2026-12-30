import SwiftUI

let bandLabels = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

struct MixerView: View {
    @Binding var mix: Mix
    let playing: Bool
    let tune: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("对比", selection: $mix.wet) {
                        Text("A  原声").tag(false)
                        Text("B  增强").tag(true)
                    }.pickerStyle(.segmented).frame(width: 260)
                    Button("切换 A/B") { mix.wet.toggle() }.keyboardShortcut("b", modifiers: .command)
                    Spacer()
                    Text(mix.wet ? "正在应用 · " + mix.title : "原声 · 数据逐位不变").foregroundStyle(.secondary)
                }
                profiles
                equalizer
                HStack {
                    Text("宽度  \(100 + Int(mix.width))%").frame(width: 100)
                    Slider(value: $mix.width, in: -100...100, step: 1)
                    Text("平衡  \(Int(mix.pan))").frame(width: 90)
                    Slider(value: $mix.pan, in: -100...100, step: 1)
                    Button("居中") { mix.pan = 0 }
                }
                enhancements
                calibration
                Text("宽度 100% 为原始立体声，单声道素材加宽无效 · 切换 A/B 时自动匹配响度").font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
    }

    private var profiles: some View {
        HStack(spacing: 5) {
            ForEach(Profile.allCases, id: \.self) { p in
                Button(p.rawValue) { mix.select(p) }
                    .tint(mix.title == p.rawValue && mix.wet ? Color.accentColor : Color.secondary)
                    .buttonStyle(.bordered)
            }
            Spacer()
            Toggle("压低突发响声", isOn: $mix.compress)
        }.controlSize(.small)
    }

    private var equalizer: some View {
        DisclosureGroup("10 段均衡器  ·  ±6 dB") {
            HStack(spacing: 12) {
                ForEach(0..<10, id: \.self) { j in
                    VStack(spacing: 3) {
                        Text(String(format: "%+.0f", mix.gains[j])).monospacedDigit()
                        Slider(value: $mix.gains[j], in: -6...6, step: 1)
                            .frame(width: 100).rotationEffect(.degrees(-90)).frame(width: 32, height: 104)
                            .accessibilityLabel(bandLabels[j] + " Hz")
                        Text(bandLabels[j]).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                }
            }.font(.caption)
        }
    }

    private var enhancements: some View {
        HStack {
            Toggle("小音量响度补偿", isOn: $mix.loud)
                .help("音量调低时补回人耳听不清的低音和高音，音量越低补得越多")
            Divider().frame(height: 16)
            Toggle("交叉馈送", isOn: $mix.cross)
                .help("让左右声道的低频轻微混合，接近音箱听感，久听不累")
            Slider(value: $mix.crossAmount, in: 0...100, step: 5).frame(maxWidth: 160).disabled(!mix.cross)
                .accessibilityLabel("交叉馈送强度")
            Text("\(Int(mix.crossAmount))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 42)
            Spacer()
        }
    }

    private var calibration: some View {
        HStack {
            if let cal = mix.cal {
                Toggle("GM550 听测校正", isOn: $mix.calOn)
                Text((1...8).map { String(format: "%+.0f", cal[$0]) }.joined(separator: " ")).monospacedDigit().foregroundStyle(.secondary)
                    .help("63 Hz 到 8 kHz 各段的校正量，单位 dB")
                Button("重新听测", action: tune).disabled(!playing)
                Button("清除") { mix.cal = nil }
            } else {
                Text("GM550 听测校正")
                Button("开始听测", action: tune).disabled(!playing)
                Text(playing ? "约 3 分钟，按听感拉平耳机偏多或偏少的频段" : "开启后可用").foregroundStyle(.secondary)
            }
            Spacer()
        }.controlSize(.small)
    }
}
