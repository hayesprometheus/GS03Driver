import SwiftUI

struct TunerView: View {
    @ObservedObject var model: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let t = model.tuning {
                HStack {
                    Label("GM550 听测校正", systemImage: "ear").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(t.step + 1) / \(Tuning.bands.count)").monospacedDigit().foregroundStyle(Color.studioMuted)
                }
                ProgressView(value: Double(t.step + 1), total: Double(Tuning.bands.count)).tint(.studioMint)
                Text("你会反复听到两个音：先是固定的参考音，后是测试音。拖动滑块，直到两个音听起来一样响。音高不同是正常的，只比较响度。")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 12) {
                    Text("\(Int(t.frequency)) Hz")
                        .font(.system(size: 24, weight: .medium, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Color.studioMint)
                    HStack {
                        Text("测试音轻一点")
                        Slider(value: Binding(get: { model.tuning?.offsets[t.step] ?? 0 }, set: { model.tuning?.offsets[t.step] = $0 }),
                               in: -Tuning.range...Tuning.range)
                            .accessibilityLabel("测试音响度")
                        Text("响一点")
                    }
                }.padding(16).studioSurface()
                HStack {
                    Text("音量")
                    Slider(value: $model.volume, in: model.volumeRange, step: 1).accessibilityLabel("音量")
                    Text("\(Int(model.volume)) dB").monospacedDigit().frame(width: 56, alignment: .trailing)
                }
                Text("音量保持在平时听歌的位置，开始后尽量不再改动。听不清低音时，请确认耳罩贴合。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("取消", role: .cancel) { model.endTuning(apply: false) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("上一步") { model.tuning?.step -= 1 }.disabled(t.step == 0)
                        .buttonStyle(StudioButton()).frame(width: 80)
                    if t.step + 1 < Tuning.bands.count {
                        Button("一样响，下一步") { model.tuning?.step += 1 }.buttonStyle(StudioButton(selected: true)).frame(width: 136)
                    } else {
                        Button("完成并应用") { model.endTuning(apply: true) }.buttonStyle(StudioButton(selected: true)).frame(width: 136)
                    }
                }
            }
        }.font(.system(size: 13)).tint(.studioMint).padding(24).frame(width: 560).background(Color.studioBase).preferredColorScheme(.dark)
    }
}
