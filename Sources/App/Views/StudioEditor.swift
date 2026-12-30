import SwiftUI
import UniformTypeIdentifiers

struct StudioEditor: View {
    @ObservedObject var model: Manager
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var channel = 0
    @State private var importing = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("专业调音").font(.title2.bold())
                ProfileMenu(model: model).frame(width: 140)
                Spacer()
                Toggle("B 增强", isOn: $model.mix.wet).toggleStyle(.switch)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ResponseCurve(mix: model.mix, volume: model.loudnessVolume)
                .padding(14).background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 12))
            Picker("调音", selection: $page) {
                Text("场景与空间").tag(0)
                Text("参数均衡器").tag(1)
                Text("个人校正").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch page {
                case 0: scenes
                case 1: equalizer
                default: personal
                }
            }.frame(height: 275, alignment: .top)
        }
        .padding(22).frame(width: 750)
        .background(Color.studioBase).tint(.studioMint).preferredColorScheme(.dark)
    }

    private var scenes: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                ForEach(Profile.scenes, id: \.self) { profile in
                    Button(profile.rawValue) { model.mix.select(profile) }
                        .buttonStyle(StudioButton(selected: model.currentPreset == profile.rawValue))
                }
            }
            Picker("虚拟扬声器", selection: $model.mix.studio.space) {
                ForEach(SpaceMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
            }.pickerStyle(.segmented)
            Text("双声道 HRTF 模拟 · 游戏强调方向，影院增加早期反射。开启空间模式会暂停交叉馈送。")
                .foregroundStyle(.secondary)
            HStack {
                Toggle("动态低频 EQ", isOn: $model.mix.studio.dynamicBass)
                    .help("仅在低频峰值较强时衰减低频")
                Spacer()
                Toggle("分频加宽", isOn: $model.mix.studio.split)
                    .help("减少 150 Hz 以下的声场宽度变化")
                Spacer()
                Toggle("智能响度补偿", isOn: $model.mix.studio.smart)
                    .disabled(!model.mix.loud)
                    .help("开启小音量响度补偿后，根据低音增益限制额外补偿")
            }.toggleStyle(.switch)
            Toggle("小音量响度补偿", isOn: $model.mix.loud)
        }
    }

    private var equalizer: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("三段峰值滤波器").font(.headline)
                Spacer()
                Button("重置三段") { model.mix.studio.bands = StudioMix.defaults }
            }
            ForEach(0..<3, id: \.self) { i in
                PeakControls(band: $model.mix.studio.bands[i])
            }
            Text("频率采用对数刻度。Q 越大，调节的频带越窄。增益设为 0 dB 可旁通该段。")
                .foregroundStyle(.secondary)
        }
    }

    private var curve: Binding<[Double]> {
        switch channel {
        case 0: return $model.mix.studio.target
        case 1: return $model.mix.studio.left
        default: return $model.mix.studio.right
        }
    }

    private var personal: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Toggle("启用校正", isOn: $model.mix.studio.correction)
                Picker("曲线", selection: $channel) {
                    Text("目标").tag(0)
                    Text("左耳").tag(1)
                    Text("右耳").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
                Spacer()
                Button("重置本页") { curve.wrappedValue = StudioMix.neutral }
                Button("导入频响") { importing = true }
                Button("生成双耳 EQ") {
                    model.mix.studio.generate()
                    channel = 1
                }
            }
            HStack(spacing: 0) {
                ForEach(bandLabels.indices, id: \.self) { i in
                    VStack(spacing: 2) {
                        Text(String(format: "%+.1f", curve.wrappedValue[i])).monospacedDigit().foregroundStyle(Color.studioMint)
                        Fader(gain: curve[i], label: bandLabels[i], step: 0.5)
                        Text(bandLabels[i])
                    }.frame(maxWidth: .infinity)
                }
            }
            HStack {
                if model.mix.studio.measured != nil {
                    Button("移除测量数据") { model.mix.studio.measured = nil }
                }
                Text(model.mix.studio.measured == nil ? "当前按平直频响计算" : "已导入耳机频响")
                Text("· 生成会按目标覆盖左右耳 EQ，左右耳推子可直接微调。")
            }
            Text("CSV / TXT · 31 Hz 至 16 kHz，按频率、左耳 dB、右耳 dB 排列。两列数据共用一条曲线。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let input = try String(contentsOf: url, encoding: .utf8)
                let measured = try StudioMix.parse(input)
                model.mix.studio.measured = measured
                channel = 0
            } catch {
                message = error.localizedDescription
            }
        }
        .alert("频响导入失败", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) {
            Button("确定") { message = "" }
        } message: { Text(message) }
    }
}

private struct PeakControls: View {
    @Binding var band: PeakBand

    var body: some View {
        HStack(spacing: 18) {
            VStack {
                Text("频率  \(Int(band.hz)) Hz")
                Slider(value: Binding(get: { log10(band.hz) }, set: { band.hz = pow(10, $0).rounded() }),
                       in: log10(20.0)...log10(20000.0)).accessibilityLabel("中心频率")
            }
            VStack {
                Text(String(format: "Q  %.1f", band.q))
                Slider(value: $band.q, in: 0.3...8, step: 0.1).accessibilityLabel("品质因数")
            }
            VStack {
                Text(String(format: "增益  %+.1f dB", band.gain))
                Slider(value: $band.gain, in: -6...6, step: 0.5).accessibilityLabel("增益")
            }
        }.monospacedDigit()
    }
}
