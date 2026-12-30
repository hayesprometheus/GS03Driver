import SwiftUI

struct Fader: View {
    @Binding var gain: Double
    let label: String
    var step = 1.0
    @State private var hover = false

    var body: some View {
        ZStack {
            Canvas { context, size in
                for tick in -6...6 {
                    let width: CGFloat = tick.isMultiple(of: 3) ? 6 : 3
                    let y = size.height / 2 + CGFloat(tick * 10)
                    for side: CGFloat in [-1, 1] {
                        let x = size.width / 2 + side * 11 - width / 2
                        context.fill(Path(CGRect(x: x, y: y, width: width, height: 1)), with: .color(.white.opacity(0.2)))
                    }
                }
            }
            Capsule().fill(Color.studioBase).frame(width: 7, height: 126)
                .overlay(Capsule().strokeBorder(.white.opacity(0.09)))
            Capsule().fill(Color.studioMint).frame(width: 3, height: abs(gain) * 10)
                .offset(y: -gain * 5)
            RoundedRectangle(cornerRadius: 4)
                .fill(LinearGradient(colors: [Color(white: 0.98), Color(white: 0.78), Color(white: 0.62)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 26, height: 14)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.5)))
                .overlay(Capsule().fill(Color.studioPanel).frame(width: 18, height: 2))
                .shadow(color: hover ? .studioMint.opacity(0.6) : .black.opacity(0.5), radius: 4)
                .offset(y: -gain * 10)
        }
        .frame(width: 46, height: 138).contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { gain = 0 }
        .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
            let next = min(6, max(-6, ((69 - Double(drag.location.y)) / (10 * step)).rounded() * step))
            if gain != next { gain = next }
        })
        .accessibilityRepresentation {
            Slider(value: $gain, in: -6...6, step: step) { Text(label + " Hz") }
                .accessibilityValue(String(format: "%.1f dB", gain))
        }
        .help("\(label) Hz · 拖动调节 ±6 dB，双击归零")
    }
}

struct ResponseCurve: View {
    let mix: Mix
    let volume: Double

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text("B 增强 · 静态频响").font(.headline)
                Spacer()
                Text("● 左耳").foregroundStyle(Color.studioMint)
                Text("● 右耳").foregroundStyle(Color.studioBlue)
            }
            Canvas { context, size in
                guard let preview = bridge_preview() else { return }
                var left = [Float](repeating: 0, count: 601)
                var right = left
                mix.apply(preview, volume: volume)
                bridge_preview_end(preview, &left, &right, 601)
                let span = max(9, ceil(Double((left + right).map(abs).max() ?? 0)))
                for i in 0...4 {
                    let y = size.height * CGFloat(i) / 4
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                 with: .color(i == 2 ? .secondary : .studioTrack))
                }
                for (values, color) in [(right, Color.studioBlue), (left, Color.studioMint)] {
                    var line = Path()
                    for (i, db) in values.enumerated() {
                        let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                        let y = size.height * CGFloat(1 - Double(db) / span) / 2
                        let point = CGPoint(x: x, y: y)
                        if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    }
                    context.stroke(line, with: .color(color), lineWidth: 2)
                }
                for sign in [-1.0, 0, 1] {
                    let text = Text(sign == 0 ? "0 dB" : String(format: "%+.0f dB", span * sign)).font(.caption).foregroundColor(.secondary)
                    context.draw(text, at: CGPoint(x: 0, y: size.height / 2 - CGFloat(sign) * (size.height / 2 - 9)), anchor: .leading)
                }
            }
            HStack {
                Text("20 Hz")
                Spacer()
                Text("200 Hz")
                Spacer()
                Text("2 kHz")
                Spacer()
                Text("20 kHz")
            }.foregroundStyle(.secondary)
        }.frame(height: 180).help("双声道等功率、互不相关输入。包含校正、响度、EQ、声场和平衡。动态处理按未触发计算，省略总音量和整体衰减。")
    }
}
