import SwiftUI

struct TunerView: View {
    @ObservedObject var model: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let t = model.tuning {
                Text("GM550 听测校正").font(.title2.bold())
                Text("第 \(t.step + 1) 步，共 \(Tuning.bands.count) 步 · \(t.frequency) Hz").foregroundStyle(.secondary)
                Text("你会反复听到两个音：先是固定的参考音，后是测试音。拖动滑块，直到两个音听起来一样响。音高不同是正常的，只比较响度。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("测试音轻一点")
                    Slider(value: Binding(get: { model.tuning?.offsets[t.step] ?? 0 }, set: { model.tuning?.offsets[t.step] = $0 }),
                           in: -Tuning.range...Tuning.range)
                        .accessibilityLabel("测试音响度")
                    Text("响一点")
                }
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
                    if t.step + 1 < Tuning.bands.count {
                        Button("一样响，下一步") { model.tuning?.step += 1 }.buttonStyle(.borderedProminent)
                    } else {
                        Button("完成并应用") { model.endTuning(apply: true) }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }.padding(24).frame(width: 560)
    }
}
