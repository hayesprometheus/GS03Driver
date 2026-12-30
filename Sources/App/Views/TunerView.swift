import SwiftUI

struct TunerView: View {
    @ObservedObject var model: Manager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let t = model.tuning {
                HStack {
                    Label("GM550 听测校正", systemImage: "ear").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(t.round == 3 ? "加测" : "第 \(t.round) 遍，共 2 遍").foregroundStyle(Color.studioMuted)
                    Text("\(t.index + 1) / \(t.total)").monospacedDigit().foregroundStyle(Color.studioMuted)
                }
                ProgressView(value: Double(t.index + 1), total: Double(t.total)).tint(.studioMint)
                Text(t.round == 3 ? "这一段前两遍相差较大，再确认一次。方法相同：拖动滑块，直到两个音听起来一样响。"
                     : "你会在一只耳朵里反复听到两个音：先是固定的参考音，后是测试音。拖动滑块，直到两个音听起来一样响。音高不同是正常的，只比较响度。")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 12) {
                    HStack(spacing: 14) {
                        ForEach(0...1, id: \.self) { ear in
                            let on = t.current.ear == ear
                            Text(ear == 0 ? "左耳" : "右耳").font(.system(size: 13, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? Color.studioBase : .studioMuted)
                                .padding(.horizontal, 12).padding(.vertical, 4)
                                .background(on ? Color.studioMint : .clear, in: Capsule())
                                .accessibilityAddTraits(on ? .isSelected : [])
                        }
                        Text("\(Int(t.frequency)) Hz")
                            .font(.system(size: 24, weight: .medium, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Color.studioMint).frame(width: 120)
                    }
                    HStack {
                        Text("测试音轻一点")
                        Slider(value: Binding(get: { model.tuning?.position ?? 0 }, set: { model.tuning?.position = $0 }),
                               in: -Tuning.travel...Tuning.travel)
                            .accessibilityLabel("测试音响度")
                        Text("响一点")
                    }
                    Text("每次的起点故意不同，滑块停在哪里不重要，以听感为准。").font(.caption).foregroundStyle(.secondary)
                }.padding(16).frame(maxWidth: .infinity).studioSurface()
                HStack {
                    Text("音量")
                    Slider(value: $model.volume, in: model.volumeRange, step: 1).accessibilityLabel("音量")
                    Text("\(Int(model.volume)) dB").monospacedDigit().frame(width: 56, alignment: .trailing)
                }
                Text("音量保持在平时听歌的位置，开始后尽量不再改动。听不清低音时，请确认耳罩贴合。").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("暂停并退出", role: .cancel) { model.endTuning(apply: false) }.keyboardShortcut(.cancelAction)
                        .help("进度会保留到退出应用为止")
                    if t.index > 0 { Button("从头开始") { model.restartTuning() } }
                    Spacer()
                    Button("上一步") { model.tuning?.back() }.disabled(t.index == 0)
                        .buttonStyle(StudioButton()).frame(width: 80)
                    if !t.isLast {
                        Button("一样响，下一步") { model.tuning?.next() }.buttonStyle(StudioButton(selected: true)).frame(width: 136)
                    } else {
                        Button("完成并应用") { model.endTuning(apply: true) }.buttonStyle(StudioButton(selected: true)).frame(width: 136)
                    }
                }
            }
        }.font(.system(size: 13)).tint(.studioMint).padding(24).frame(width: 560).background(Color.studioBase).preferredColorScheme(.dark)
    }
}
