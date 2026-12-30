import SwiftUI

struct MainView: View {
    @ObservedObject var model: Manager
    @State private var editPresets = false
    @State private var showStatusDetails = false

    private var time: String { String(format: "%d:%02d:%02d", model.elapsed / 3600, model.elapsed / 60 % 60, model.elapsed % 60) }

    /// 一句话说明声音现在怎么走。
    private var path: String {
        if model.phase == .playing { return "声音路线：系统 → 本软件（\(model.mix.wet ? "B 增强" : "A 原声")）→ \(model.destination.label) → 耳机" }
        if model.phase != .idle { return "请稍候" }
        if model.outputName.isEmpty { return "等待系统音频设备" }
        return "声音路线：系统 → \(model.outputName)，不经过本软件，没有音效" + (model.outputName.contains("GS03") ? "，可能有沙沙声" : "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 7) {
                    header
                    statusStrip
                }
                HStack(spacing: 12) {
                    SpectrumView(levels: model.levels)
                    VolumeDial(value: $model.volume, range: model.volumeRange, muted: $model.muted,
                               enabled: model.usesJack || model.phase != .idle)
                }
                MixerView(model: model)
                footer
            }.padding(.horizontal, 20).padding(.vertical, 16)
        }
        .background(Color.studioBase)
        .frame(minWidth: 840, minHeight: 560)
        .sheet(isPresented: Binding(get: { model.tuning != nil }, set: { if !$0 { model.endTuning(apply: false) } })) {
            TunerView(model: model)
        }
        .tint(.studioMint)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            StudioMenu(title: model.destination.label, icon: "headphones", width: 174) {
                Picker("耳机插在", selection: $model.destination) {
                    ForEach(Destination.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.inline)
            }
            .disabled(model.phase != .idle)
            .help("耳机插在 · 关闭音频处理后可切换")

            Divider().frame(height: 16)
            HStack(spacing: 6) {
                Circle().fill(model.phase == .playing ? Color.studioMint : .secondary)
                    .frame(width: 6, height: 6)
                Text(phaseLabel)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(Color.studioMuted)
            .frame(width: 112, alignment: .leading)

            Spacer(minLength: 4)
            ProfileMenu(model: model)
            Button { editPresets = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(StudioButton()).frame(width: 32)
                .help("保存和管理自定义预设").accessibilityLabel("管理预设")
                .sheet(isPresented: $editPresets) { PresetEditor(model: model) }
            StudioWindowButton(target: "mini").labelStyle(.iconOnly)
                .buttonStyle(StudioButton()).frame(width: 32)
            Divider().frame(height: 16)
            HStack(spacing: 0) {
                mode("A  原声", wet: false)
                mode("B  增强", wet: true)
            }
            .padding(3).studioSurface(radius: 10)
            .help("切换 A/B 并自动匹配响度（⌘B）")
            Button {
                if model.phase == .idle { model.start() } else { model.stop() }
            } label: {
                Label(model.phase == .idle ? "开启" : "关闭", systemImage: "power")
            }
            .disabled(model.phase == .stopping || (model.phase == .idle && model.route == nil))
            .buttonStyle(StudioButton(selected: true, height: 34)).frame(width: 82)
        }
        .frame(height: 38)
    }

    private func mode(_ title: String, wet: Bool) -> some View {
        let selected = model.mix.wet == wet
        return Button(title) { model.mix.wet = wet }
            .buttonStyle(StudioButton(selected: selected, height: 28, subtle: true)).frame(width: 70)
            .keyboardShortcut(selected ? nil : KeyboardShortcut("b", modifiers: .command))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var phaseLabel: String {
        switch model.phase {
        case .idle: return "未开启"
        case .starting: return "开启中"
        case .playing: return "已开启  " + time
        case .stopping: return "关闭中"
        }
    }

    private var warnings: [String] {
        var messages = [String]()
        if !model.problem.isEmpty { messages.append(model.problem) }
        if model.phase == .playing && !model.outputIsBlackHole {
            messages.append("系统声音正从「\(model.outputName)」直接播放。请在系统设置的声音输出里选择 BlackHole 2ch。")
        } else if model.phase == .idle && model.outputIsBlackHole {
            messages.append("现在听不到声音。请点「开启」，或在系统设置的声音输出里选择其他设备。")
        }
        if model.headphonesInJack {
            messages.append("检测到耳机插在 Mac mini 耳机孔，请在上方切换到对应设备。")
        }
        return messages
    }

    private var statusStrip: some View {
        let alerts = warnings
        let hasStatus = !["未开启", "已开启"].contains(model.status) && !model.status.isEmpty
        let messages = alerts + (hasStatus ? [model.status] : []) + [path]
        let summary = messages[0]
        return HStack(spacing: 6) {
            Image(systemName: alerts.isEmpty ? "waveform.path" : "exclamationmark.triangle")
                .foregroundStyle(alerts.isEmpty ? Color.secondary : .orange)
            Text(summary)
                .foregroundStyle(alerts.isEmpty ? Color.secondary : .orange)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(messages.joined(separator: "\n"))
            Button {
                showStatusDetails.toggle()
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("音频状态详情")
            .help("音频状态详情")
            .popover(isPresented: $showStatusDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                        Text(message).foregroundStyle(index < alerts.count ? Color.orange : .primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.system(size: 12)).padding(14).frame(width: 350, alignment: .leading)
            }
            Divider().frame(height: 12).padding(.horizontal, 6)
            Toggle("自动切换输出", isOn: $model.autoSwitch)
                .toggleStyle(.switch).controlSize(.mini).fixedSize()
                .help("开启时自动接入 BlackHole 2ch，关闭时恢复原来的输出设备")
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.studioMuted)
        .padding(.horizontal, 4)
        .frame(height: 22)
    }

    private var footer: some View {
        let note = model.usesJack
            ? "音量旋钮控制耳机孔的系统音量。"
            : "开启期间 GS03 的麦克风和按键不可用，声音约有 0.05 秒延迟。免密码：" + model.passwordless.rawValue + "。"
        return HStack(spacing: 6) {
            Image(systemName: model.usesJack ? "headphones" : "mic.slash")
            Text(note).lineLimit(1).help(note)
            Spacer()
            if model.phase == .playing && model.mix.wet && model.makeup > 0.05 {
                Text(String(format: "响度匹配  +%.1f dB", model.makeup))
                    .monospacedDigit().fixedSize()
                    .help("B 已自动补回音量，与 A 响度接近")
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
        .font(.system(size: 11)).foregroundStyle(Color.studioMuted)
    }
}
