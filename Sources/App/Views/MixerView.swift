import SwiftUI

let bandLabels = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

struct MixerView: View {
    @ObservedObject var model: Manager
    @State private var showCurve = false
    @State private var editing = false
    @State private var showCalibration = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Label {
                    Text("均衡器").font(.system(size: 13, weight: .semibold))
                } icon: {
                    Image(systemName: "slider.vertical.3").foregroundStyle(Color.studioMint)
                }.fixedSize()
                HStack(spacing: 2) {
                    ForEach(Profile.original, id: \.self) { profile in
                        let selected = model.currentPreset == profile.rawValue
                        Button(profile.rawValue) { model.mix.select(profile) }
                            .buttonStyle(StudioButton(selected: selected, height: 26, subtle: true))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3).background(Color.studioBase, in: RoundedRectangle(cornerRadius: 9))
                Button { showCurve.toggle() } label: {
                    Label(showCurve ? "推子" : "曲线", systemImage: showCurve ? "slider.vertical.3" : "chart.xyaxis.line")
                }.buttonStyle(StudioButton(selected: showCurve, height: 30)).frame(width: 68)
                Button { editing = true } label: {
                    Label("专业调音", systemImage: "dial.medium")
                }
                .buttonStyle(StudioButton(height: 30)).frame(width: 94)
                .sheet(isPresented: $editing) { StudioEditor(model: model) }
            }
            Group {
                if showCurve {
                    ResponseCurve(mix: model.mix, volume: model.loudnessVolume)
                } else {
                    equalizer
                }
            }.frame(height: 180)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .studioSurface()

        soundControls
    }

    private var equalizer: some View {
        HStack(spacing: 6) {
            ZStack {
                Text("dB").offset(y: -82)
                Text("+6").offset(y: -60)
                Text("0")
                Text("−6").offset(y: 60)
                Text("Hz").offset(y: 82)
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(Color.studioMuted)
            .frame(width: 22)
            HStack(spacing: 0) {
                ForEach(bandLabels.indices, id: \.self) { j in
                    let gain = model.mix.gains[j]
                    VStack(spacing: 6) {
                        Text(gain == 0 ? "0" : String(format: "%+.0f", gain))
                            .foregroundStyle(gain == 0 ? Color.studioMuted : .studioMint)
                        Fader(gain: $model.mix.gains[j], label: bandLabels[j])
                        Text(bandLabels[j]).foregroundStyle(Color.studioMuted)
                    }.frame(maxWidth: .infinity)
                }
            }
            .font(.system(size: 12, weight: .medium)).monospacedDigit()
            .background {
                VStack(spacing: 0) {
                    ForEach(0...4, id: \.self) { i in
                        if i > 0 { Spacer() }
                        Rectangle().fill(.white.opacity(i == 2 ? 0.23 : 0.065)).frame(height: 1)
                    }
                }.frame(height: 120)
            }
        }.help("10 段均衡器 · ±6 dB · 双击推子归零")
    }

    private var soundControls: some View {
        HStack(spacing: 18) {
            VStack(spacing: 8) {
                HStack {
                    Text("声场宽度")
                    Spacer()
                    readout("\(100 + Int(model.mix.width))%")
                }.frame(height: 20)
                Slider(value: $model.mix.width, in: -100...100, step: 1)
                    .accessibilityLabel("宽度").help("100% 为原始立体声，单声道素材加宽无效")
                switchRow("小音量响度补偿", value: $model.mix.loud)
                    .help("音量调低时补回人耳听不清的低音和高音")
            }.frame(maxWidth: .infinity)
            Divider().frame(height: 76)
            VStack(spacing: 8) {
                HStack {
                    Text("左右平衡")
                    Button { model.mix.pan = 0 } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).help("恢复居中").accessibilityLabel("恢复居中")
                    Spacer()
                    readout(model.mix.pan == 0 ? "居中" : String(format: "%+.0f", model.mix.pan))
                }.frame(height: 20)
                Slider(value: $model.mix.pan, in: -100...100, step: 1).accessibilityLabel("平衡")
                switchRow("压低突发响声", value: $model.mix.compress)
            }.frame(maxWidth: .infinity)
            Divider().frame(height: 76)
            VStack(spacing: 8) {
                let spatial = model.mix.studio.space != .off
                HStack {
                    Toggle("交叉馈送", isOn: $model.mix.cross)
                        .disabled(spatial)
                        .help(spatial ? "空间模式开启时暂停交叉馈送" : "混合左右声道的低频，接近音箱听感")
                    Spacer()
                    readout(spatial ? "已暂停" : "\(Int(model.mix.crossAmount))%")
                }.frame(height: 20)
                Slider(value: $model.mix.crossAmount, in: 0...100, step: 5)
                    .disabled(!model.mix.cross || spatial).accessibilityLabel("交叉馈送强度")
                calibration.frame(height: 22)
            }.frame(maxWidth: .infinity)
        }
        .toggleStyle(.switch).controlSize(.small)
        .font(.system(size: 12)).lineLimit(1)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .studioSurface()
    }

    private func switchRow(_ title: String, value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden().fixedSize()
        }.frame(height: 22)
    }

    private func readout(_ value: String) -> some View {
        Text(value).monospacedDigit().foregroundStyle(Color.studioMint)
    }

    private var calibrationRows: [(String, [Double])] {
        if let ears = model.mix.ears { return [("左耳", ears[0]), ("右耳", ears[1])] }
        return model.mix.cal.map { [("双耳", $0)] } ?? []
    }

    private var calibration: some View {
        HStack(spacing: 7) {
            if model.mix.cal != nil || model.mix.ears != nil || model.earCalibration != nil {
                Toggle("听测校正", isOn: $model.mix.calOn).fixedSize()
                Spacer()
                Button("重测", action: model.startTuning).disabled(model.phase != .playing)
                    .help("左右耳分别听测两遍，约 12 分钟，可中途暂停。旧版校正不受影响")
                Button { showCalibration = true } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("查看或清除校正")
                    .popover(isPresented: $showCalibration) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("GM550 听测校正 · dB").font(.headline)
                            if model.mix.cal != nil, model.earCalibration != nil || model.mix.ears != nil {
                                Picker("使用", selection: $model.usesEarCalibration) {
                                    Text("左右耳").tag(true)
                                    Text("旧版").tag(false)
                                }.pickerStyle(.segmented)
                            }
                            Grid(horizontalSpacing: 14, verticalSpacing: 6) {
                                GridRow {
                                    Text("")
                                    ForEach(1...8, id: \.self) { Text(bandLabels[$0]) }
                                }.foregroundStyle(Color.studioMuted)
                                ForEach(calibrationRows, id: \.0) { name, values in
                                    GridRow {
                                        Text(name).foregroundStyle(Color.studioMuted)
                                        ForEach(1...8, id: \.self) { Text(String(format: "%+.1f", values[$0])).monospacedDigit() }
                                    }
                                }
                            }
                            Button(model.usesEarCalibration ? "删除左右耳校正" : "删除旧版校正", role: .destructive) {
                                showCalibration = false
                                model.removeCalibration()
                            }
                        }.padding(16)
                    }
            } else {
                Label("听测校正", systemImage: "ear")
                Spacer()
                Button("开始听测", action: model.startTuning)
                    .disabled(model.phase != .playing)
                    .help(model.phase == .playing ? "左右耳分别听测两遍，约 12 分钟，可中途暂停" : "开启音频处理后可用")
            }
        }.buttonStyle(.borderless)
    }
}
