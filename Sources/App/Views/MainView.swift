import SwiftUI

struct MainView: View {
    @ObservedObject var model: Manager

    private var time: String { String(format: "%d:%02d:%02d", model.elapsed / 3600, model.elapsed / 60 % 60, model.elapsed % 60) }

    /// 一句话说明声音现在怎么走。
    private var path: String {
        if model.phase == .playing { return "声音路线：系统 → 本软件（\(model.mix.wet ? "B 增强" : "A 原声")）→ \(model.destination.label) → 耳机" }
        if model.phase != .idle { return "请稍候" }
        return "声音路线：系统 → \(model.outputName)，不经过本软件，没有音效" + (model.outputName.contains("GS03") ? "，可能有沙沙声" : "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("GM550 Audio Studio").font(.largeTitle.bold())
                    Spacer()
                    Label(model.phase == .playing ? "已开启 " + time : "未开启", systemImage: "waveform")
                        .monospacedDigit().foregroundStyle(model.phase == .playing ? Color.green : Color.secondary)
                }
                Picker("耳机插在", selection: $model.destination) {
                    ForEach(Destination.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).disabled(model.phase != .idle)
                controls
                MixerView(mix: $model.mix, playing: model.phase == .playing, tune: model.startTuning)
                SpectrumView(levels: model.levels)
                Text(model.usesJack
                     ? "音量滑块就是耳机孔的系统音量。"
                     : "开启期间 GS03 的麦克风和按键不可用，声音约有 0.05 秒延迟。免密码：" + model.passwordless.rawValue + "。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }
        .frame(minWidth: 840, minHeight: 560)
        .onAppear { model.open() }
        .sheet(isPresented: Binding(get: { model.tuning != nil }, set: { if !$0 { model.endTuning(apply: false) } })) {
            TunerView(model: model)
        }
    }

    private var controls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    if model.phase == .idle {
                        Button("开启") { model.start() }.buttonStyle(.borderedProminent).disabled(model.route == nil)
                    } else {
                        Button("关闭") { model.stop() }.disabled(model.phase == .stopping)
                    }
                    Text(model.status).font(.headline).textSelection(.enabled)
                    Spacer()
                }
                if !model.problem.isEmpty {
                    Label(model.problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if model.phase == .playing && !model.outputIsBlackHole {
                    Label("系统声音没有进入本软件，正从「\(model.outputName)」直接播放。请在系统设置的声音输出里选择 BlackHole 2ch",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if model.phase == .idle && model.outputIsBlackHole {
                    Label("现在听不到声音。请点「开启」，或在系统设置的声音输出里选择其他设备",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text(path).foregroundStyle(.secondary)
                }
                if model.headphonesInJack {
                    Label("耳机插在 Mac mini 耳机孔，请在上方改选「Mac mini 耳机孔」再开启", systemImage: "headphones").foregroundStyle(.orange)
                }
                Toggle("开启时自动接入系统声音，关闭时恢复原来的输出设备", isOn: $model.autoSwitch)
                    .help("开启后，系统声音输出会显示为 BlackHole 2ch，这是把声音送进本软件的内部通道")
                HStack {
                    Text("音量")
                    Slider(value: $model.volume, in: model.volumeRange, step: 1).accessibilityLabel("音量")
                        .disabled(!model.usesJack && model.phase == .idle)
                    Text("\(Int(model.volume)) dB").monospacedDigit().frame(width: 56, alignment: .trailing)
                    Toggle("静音", isOn: $model.muted)
                }
                if model.phase == .playing && model.mix.wet && model.makeup > 0.05 {
                    Text(String(format: "B 已自动补回 %.1f dB，与 A 响度接近", model.makeup)).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(6)
        }
    }
}
