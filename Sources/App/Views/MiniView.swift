import SwiftUI

struct StudioWindowButton: View {
    let target: String
    var menuBar = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            let source = NSApp.keyWindow
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: target)
            if !menuBar { source?.performClose(nil) }
        } label: {
            Label(target == "mini" ? "迷你模式" : "主窗口",
                  systemImage: target == "mini" ? "rectangle.compress.vertical" : "macwindow")
        }.help(target == "mini" ? "切换到迷你模式" : "打开主窗口")
    }
}

struct MiniView: View {
    @ObservedObject var model: Manager
    var menuBar = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(model.destination.label, systemImage: "headphones")
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                StudioWindowButton(target: "main", menuBar: menuBar)
                    .buttonStyle(StudioButton(height: 28)).frame(width: 80)
                if menuBar {
                    StudioWindowButton(target: "mini", menuBar: true)
                        .labelStyle(.iconOnly).buttonStyle(StudioButton(height: 28)).frame(width: 30)
                }
            }
            SpectrumView(levels: model.levels, compact: true)
            HStack {
                Button { model.muted.toggle() } label: {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }.buttonStyle(StudioButton(selected: model.muted, height: 28)).frame(width: 30)
                .accessibilityLabel(model.muted ? "取消静音" : "静音")
                Slider(value: $model.volume, in: model.volumeRange, step: 1)
                    .accessibilityLabel("音量").disabled(!model.usesJack && model.phase == .idle)
                Text("\(Int(model.volume)) dB").monospacedDigit().frame(width: 55)
            }
            HStack {
                ProfileMenu(model: model)
                Spacer()
                Button(model.phase == .idle ? "开启" : "关闭") {
                    if model.phase == .idle { model.start() } else { model.stop() }
                }
                .disabled(model.phase == .stopping || (model.phase == .idle && model.route == nil))
                .buttonStyle(StudioButton(selected: true)).frame(width: 75)
            }.disabled(model.tuning != nil)
            HStack {
                let status = model.problem.isEmpty ? model.status : model.problem
                Text(status)
                    .foregroundStyle(.secondary).lineLimit(1).help(status)
                Spacer()
                if menuBar {
                    Button("退出") { NSApp.terminate(nil) }.buttonStyle(.borderless)
                }
            }.font(.system(size: 12)).frame(height: 22)
        }
        .padding(16).frame(width: 368)
        .background(Color.studioBase).tint(.studioMint).preferredColorScheme(.dark)
    }
}
