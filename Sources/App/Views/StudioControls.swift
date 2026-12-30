import SwiftUI

extension Color {
    static let studioBase = Color(red: 0.055, green: 0.067, blue: 0.083)
    static let studioPanel = Color(red: 0.096, green: 0.114, blue: 0.139)
    static let studioTrack = Color(red: 0.185, green: 0.215, blue: 0.255)
    static let studioMint = Color(red: 0.38, green: 0.91, blue: 0.76)
    static let studioBlue = Color(red: 0.52, green: 0.64, blue: 1)
    static let studioMuted = Color(red: 0.65, green: 0.70, blue: 0.77)
}

extension View {
    func studioSurface(radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(LinearGradient(colors: [Color.studioPanel, Color.studioPanel.opacity(0.78)],
                                      startPoint: .top, endPoint: .bottom))
        }
        .overlay(shape.strokeBorder(.white.opacity(0.075), lineWidth: 1).allowsHitTesting(false))
    }
}

struct StudioMenu<Content: View>: View {
    let title: String
    let icon: String
    let width: CGFloat
    @ViewBuilder let content: () -> Content

    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        menu
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.studioMint.opacity(focused ? 0.7 : (hovering && enabled ? 0.3 : 0)), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
    }

    @ViewBuilder private var menu: some View {
        let control = Menu(content: content) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.studioMint)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: enabled ? "chevron.down" : "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.studioMuted)
                    .frame(width: 12)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 10)
            .frame(width: width, height: 32)
            .studioSurface(radius: 8)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(MenuButtonStyle())
        .focused($focused)
        .accessibilityLabel(title)

        if #available(macOS 14, *) {
            control.focusEffectDisabled()
        } else {
            control
        }
    }

    // 锁图标表示设备暂时不可切换，播放时仍需看清当前输出。
    private struct MenuButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
        }
    }
}

struct StudioButton: ButtonStyle {
    var selected = false
    var height: CGFloat = 32
    var subtle = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let fill = selected ? Color.studioMint : Color.white.opacity(subtle ? 0 : 0.065)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(selected ? Color.studioBase : (subtle && !hovering ? .studioMuted : .white))
            .frame(maxWidth: .infinity).frame(height: height)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(selected || subtle ? 0 : 0.055)))
            .contentShape(shape)
            .brightness(hovering && enabled ? 0.08 : 0)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .animation(.easeOut(duration: 0.16), value: selected)
            .onHover { hovering = $0 }
    }
}

struct DialDrag {
    static let radius: CGFloat = 81
    private let rotary: Bool
    private var previous: CGPoint
    private var level: Double

    init(start: CGPoint, level: Double) {
        previous = start
        self.level = level
        rotary = Self.distance(start) >= 48
    }

    private static func distance(_ point: CGPoint) -> CGFloat {
        hypot(point.x - radius, point.y - radius)
    }

    mutating func move(to point: CGPoint, in range: ClosedRange<Double>) -> Double {
        defer { previous = point }
        let change: Double
        if rotary {
            // 跳过穿越中心的手势，避免角度瞬间翻转。
            guard Self.distance(previous) >= 32, Self.distance(point) >= 32 else { return level.rounded() }
            let a = atan2(previous.y - Self.radius, previous.x - Self.radius)
            let b = atan2(point.y - Self.radius, point.x - Self.radius)
            let delta = atan2(sin(b - a), cos(b - a))
            guard abs(delta) <= .pi / 2 else { return level.rounded() }
            change = Double(delta) / (1.5 * .pi) * (range.upperBound - range.lowerBound)
        } else {
            change = Double(previous.y - point.y) / 5
        }
        level = min(range.upperBound, max(range.lowerBound, level + change))
        return level.rounded()
    }
}

struct VolumeDial: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    @Binding var muted: Bool
    let enabled: Bool
    @State private var drag: DialDrag?

    private var fraction: Double {
        min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    private var dial: some View {
        let accent: Color = muted ? .orange : .studioMint
        return ZStack {
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.rotate(by: .degrees(-135))
                for tick in 0...60 {
                    let major = tick.isMultiple(of: 5)
                    let mark = CGRect(x: -1, y: -80, width: 2, height: major ? 8 : 4)
                    let active = Double(tick) < fraction * 60
                    context.fill(Path(roundedRect: mark, cornerRadius: 1),
                                 with: .color(active ? accent : .studioTrack))
                    context.rotate(by: .degrees(4.5))
                }
            }
            Circle().trim(from: 0, to: 0.75)
                .stroke(Color.studioTrack, lineWidth: 3)
                .frame(width: 134, height: 134).rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: fraction * 0.75)
                .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 134, height: 134).rotationEffect(.degrees(135))
                .shadow(color: accent.opacity(0.4), radius: 4)
            Circle()
                .fill(LinearGradient(colors: [.studioTrack, .studioBase], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.04)],
                                                              startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .frame(width: 116, height: 116)
                .shadow(color: .black.opacity(0.6), radius: 6, y: 4)
            Capsule().fill(accent).frame(width: 3, height: 9)
                .offset(y: -49).rotationEffect(.degrees(-135 + 270 * fraction))
            VStack(spacing: 0) {
                Text("\(Int(value))").font(.system(size: 34, weight: .medium, design: .rounded)).monospacedDigit()
                Text("dB").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.studioMuted)
            }
        }.frame(width: DialDrag.radius * 2, height: DialDrag.radius * 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("主音量").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.studioMuted)
            dial
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { event in
                var movement = drag ?? DialDrag(start: event.startLocation, level: value)
                let next = movement.move(to: event.location, in: range)
                if next != value { value = next }
                drag = movement
            }.onEnded { _ in drag = nil })
            .onChange(of: enabled) { _ in drag = nil }
            .accessibilityRepresentation {
                Slider(value: $value, in: range, step: 1) { Text("音量") }
                    .accessibilityValue("\(Int(value)) dB")
            }
            .background {
                if enabled {
                    VolumeWheel { delta in value = min(range.upperBound, max(range.lowerBound, value + delta)) }
                }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
            .help("外圈顺时针增大、逆时针减小。中心上下拖动或用滚轮微调。")
            HStack(spacing: 8) {
                Button { value = max(range.lowerBound, value - 1) } label: { Image(systemName: "minus") }
                    .disabled(!enabled || value <= range.lowerBound).accessibilityLabel("降低音量")
                    .frame(width: 30)
                Button { muted.toggle() } label: {
                    Label(muted ? "取消静音" : "静音", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }.buttonStyle(StudioButton(selected: muted, height: 28)).frame(width: 96)
                Button { value = min(range.upperBound, value + 1) } label: { Image(systemName: "plus") }
                    .disabled(!enabled || value >= range.upperBound).accessibilityLabel("提高音量")
                    .frame(width: 30)
            }.buttonStyle(StudioButton(height: 28))
        }
        .frame(width: 226, height: 236)
        .studioSurface()
    }
}

private struct VolumeWheel: NSViewRepresentable {
    let adjust: (Double) -> Void

    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) { view.adjust = adjust }

    final class WheelView: NSView {
        var adjust: ((Double) -> Void)?
        private var monitor: Any?
        private var remainder = 0.0

        override func viewWillMove(toWindow window: NSWindow?) {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor,
                      self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                if event.momentumPhase != [] { return nil }
                if event.phase == .began { self.remainder = 0 }
                self.remainder -= event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 16 : 1)
                if abs(self.remainder) >= 1 {
                    self.adjust?(self.remainder > 0 ? 1 : -1)
                    self.remainder = self.remainder.truncatingRemainder(dividingBy: 1)
                }
                return nil
            }
        }
    }
}
