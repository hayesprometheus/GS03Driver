import SwiftUI

/// 前 10 个值为处理前、后 10 个为处理后的各频段电平（dBFS）。
@MainActor final class Levels: ObservableObject {
    @Published var db = [Float](repeating: -120, count: 20)

    func clear() { db = Array(repeating: -120, count: 20) }

    func update(_ engine: OpaquePointer) {
        var values = [Float](repeating: -120, count: 20)
        if bridge_spectrum(engine, &values) != 0 { db = values }
    }
}

struct SpectrumView: View {
    @ObservedObject var levels: Levels

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text("实时频谱").font(.headline)
                Spacer()
                Text("▮ 处理前").foregroundStyle(.cyan)
                Text("▮ 处理后").foregroundStyle(.mint)
            }
            Canvas { context, size in
                let width = size.width / 10
                for j in 0...4 {
                    let y = size.height * CGFloat(j) / 4
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.secondary.opacity(0.22)))
                }
                for i in 0..<20 {
                    let height = size.height * CGFloat(max(0, min(1, (levels.db[i] + 80) / 80)))
                    let x = width * (CGFloat(i % 10) + (i < 10 ? 0.19 : 0.52))
                    let rect = CGRect(x: x, y: size.height - height, width: width * 0.29, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(i < 10 ? .cyan : .mint))
                }
            }.frame(height: 96)
            HStack(spacing: 0) {
                ForEach(bandLabels, id: \.self) { Text($0).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
        }.font(.caption).padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }
}
