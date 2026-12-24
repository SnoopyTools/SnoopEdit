import SwiftUI

/// Editing-suite look: graphite panels, hairline borders, amber readouts, cyan accents.
enum Suite {
    static let background = Color(red: 0.055, green: 0.06, blue: 0.07)
    static let panel = Color(red: 0.10, green: 0.105, blue: 0.12)
    static let panelHi = Color(red: 0.16, green: 0.165, blue: 0.18)
    static let hairline = Color.white.opacity(0.09)
    static let label = Color.white.opacity(0.45)
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    static let cyan = Color(red: 0.18, green: 0.77, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let lcd = Color(red: 0.03, green: 0.035, blue: 0.03)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// A small caps label above a control group.
struct SuiteLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .tracking(1.2)
            .foregroundStyle(Suite.label)
    }
}

/// A recessed panel with a hairline border.
struct SuitePanel<Content: View>: View {
    var padding: CGFloat = 10
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Suite.panel)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Suite.hairline, lineWidth: 1))
            )
    }
}

/// A hardware-style key: dark cap, top highlight, lights up when active.
struct SuiteKeyStyle: ButtonStyle {
    var lit: Color? = nil
    var width: CGFloat? = nil
    var height: CGFloat = 38
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(lit ?? .white.opacity(0.85))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(key(pressed: configuration.isPressed))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.4)
    }

    @ViewBuilder private func key(pressed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(LinearGradient(colors: pressed ? [Color(white: 0.12), Color(white: 0.16)]
                                                 : [Color(white: 0.22), Color(white: 0.13)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.black.opacity(0.8), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).inset(by: 1)
                .stroke(Color.white.opacity(pressed ? 0.03 : 0.08), lineWidth: 1))
            .overlay(alignment: .top) {
                if let lit {
                    Capsule().fill(lit).frame(width: 14, height: 2.5).padding(.top, 3)
                        .shadow(color: lit, radius: 3)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: pressed ? 0 : 1, y: pressed ? 0 : 1)
    }
}

// MARK: SnoopEdit controls

extension RGBA { var ui: Color { Color(red: r, green: g, blue: b, opacity: a) }
    init(_ c: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1), a)
    }
}

/// A labelled slider. Double-tap the number to reset. An optional diamond adds keyframes.
struct SuiteSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -1...1
    var reset: Double = 0
    var text: (Double) -> String = { String(format: "%+.0f", $0 * 100) }
    var key: (on: Bool, any: Bool, tap: () -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(Suite.mono(11)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 84, alignment: .leading)
            GeometryReader { g in
                let w = g.size.width - 18
                let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let z = min(max((reset - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.7)).frame(height: 5).overlay(Capsule().stroke(Suite.hairline).frame(height: 5))
                    Capsule().fill(Suite.cyan.opacity(0.8)).frame(width: max(2, abs(f - z) * w), height: 3).offset(x: 9 + min(f, z) * w)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(LinearGradient(colors: [Color(white: 0.8), Color(white: 0.45)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 14, height: 22)
                        .overlay(Rectangle().fill(Color.black.opacity(0.6)).frame(width: 1.5, height: 14))
                        .shadow(color: .black, radius: 1, y: 1)
                        .offset(x: 2 + min(max(f, 0), 1) * w)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                    let n = min(max((v.location.x - 9) / max(1, w), 0), 1)
                    var x = range.lowerBound + n * (range.upperBound - range.lowerBound)
                    if abs(x - reset) < (range.upperBound - range.lowerBound) * 0.015 { x = reset }
                    value = x
                })
            }
            .frame(height: 30)
            Text(text(value)).font(Suite.mono(11, .semibold)).foregroundStyle(Suite.amber).lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: 46, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { value = reset }
            if let key {
                Button(action: key.tap) {
                    Image(systemName: key.on ? "diamond.fill" : "diamond").font(.system(size: 14))
                        .foregroundStyle(key.on ? Suite.amber : key.any ? Suite.amber.opacity(0.6) : Suite.label)
                        .frame(width: 26, height: 30)
                }
                .accessibilityLabel(key.on ? "Remove \(label) keyframe" : "Add \(label) keyframe")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAdjustableAction { d in
            let s = (range.upperBound - range.lowerBound) / 20
            value = min(max(value + (d == .increment ? s : -s), range.lowerBound), range.upperBound)
        }
    }
}

/// A row of selectable keys that scrolls sideways.
struct KeyRow<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var height: CGFloat = 32
    var body: some View {
        ScrollViewReader { r in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items, id: \.0) { item in
                        Button { selection = item.0 } label: { Text(item.1).font(Suite.mono(11, .semibold)).padding(.horizontal, 10).fixedSize() }
                            .buttonStyle(ChipStyle(on: selection == item.0, height: height)).id(item.0)
                    }
                }.padding(.vertical, 2)
            }
            .onAppear { r.scrollTo(selection, anchor: .center) }
        }
    }
}

struct ChipStyle: ButtonStyle {
    var on: Bool
    var height: CGFloat = 32
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(on ? Color.black : .white.opacity(0.85))
            .frame(minWidth: 38).frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? AnyShapeStyle(Suite.amber) : AnyShapeStyle(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black.opacity(0.8)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct SuiteToggle: View {
    let label: String
    @Binding var on: Bool
    init(_ l: String, _ b: Binding<Bool>) { label = l; _on = b }
    var body: some View {
        Button { on.toggle() } label: { Text(label).font(Suite.mono(11, .semibold)).padding(.horizontal, 10).lineLimit(1) }
            .buttonStyle(SuiteKeyStyle(lit: on ? Suite.cyan : nil, height: 32))
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct SuiteColor: View {
    let label: String
    @Binding var color: RGBA
    var alpha = false
    var body: some View {
        ColorPicker(selection: Binding(get: { color.ui }, set: { color = RGBA($0) }), supportsOpacity: alpha) {
            Text(label).font(Suite.mono(11)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
        }
    }
}
