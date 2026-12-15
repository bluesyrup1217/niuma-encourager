import SwiftUI
import AppKit

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}

enum Theme {
    static let popoverCornerRadius: CGFloat = 20
    static let accent = Color(nsColor: .systemBlue)
    static let accentText = Color(nsColor: .linkColor)
    static let accentBg = accent.opacity(0.12)
    static let actionBackground = Color(nsColor: .adaptive(light: .linkColor, dark: .systemBlue))
    static let actionForeground = Color(nsColor: .adaptive(light: .white, dark: .black))
    static let warningActionBackground = Color(nsColor: .adaptive(light: NSColor(hex: 0xC45852), dark: NSColor(hex: 0xBC554F)))
    static let warningActionForeground = Color.white
    static let referenceCredit = Color(nsColor: .adaptive(light: NSColor(hex: 0x166534), dark: NSColor(hex: 0x72D99B)))
    static let referenceCost = Color(nsColor: .adaptive(light: NSColor(hex: 0xB3261E), dark: NSColor(hex: 0xFF8179)))
    static let meetingCost = Color(nsColor: .adaptive(light: NSColor(hex: 0x925E00), dark: NSColor(hex: 0xFFCB22)))

    static let effectColors: [NSColor] = [
        .systemBlue, .linkColor, .systemCyan, .systemIndigo,
        NSColor.systemBlue.withAlphaComponent(0.65), NSColor.systemCyan.withAlphaComponent(0.68)
    ]
}

enum MoyuRainbow {
    static func phase(at date: Date) -> Double {
        let period: TimeInterval = 3.8
        return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
    }
}

enum Typo {
    static func tiny(_ size: CGFloat = 10) -> Font { .system(size: size, weight: .medium) }
    static func label(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium) }
    static func strong(_ size: CGFloat = 12.5) -> Font { .system(size: size, weight: .semibold) }
    static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// 圆角小图标按钮
struct IconButton: View {
    let symbol: String
    var help: String = ""
    var accented = false
    var size: CGFloat? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let baseHeight = size ?? (accented ? 24 : 22)
        let baseWidth = accented ? max(32, baseHeight + 10) : baseHeight
        let iconSize: CGFloat = accented ? max(13, baseHeight * 0.56) : max(11, baseHeight * 0.48)

        Button(action: action) {
            if #available(macOS 26.0, *) {
                let symbolView = Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(accented ? Theme.accentText : (hovering ? Color.primary : Color.secondary))
                    .frame(width: baseWidth, height: baseHeight)
                if accented {
                    symbolView
                        .glassEffect(.regular.tint(Theme.accent.opacity(hovering ? 0.34 : 0.20)).interactive(), in: Capsule())
                        .contentShape(Capsule())
                } else {
                    symbolView
                        .glassEffect(.regular.tint(hovering ? Color.primary.opacity(0.08) : nil).interactive(), in: Circle())
                        .contentShape(Circle())
                }
            } else {
                let shape = RoundedRectangle(cornerRadius: Theme.popoverCornerRadius, style: .continuous)
                Image(systemName: symbol)
                    .font(.system(size: accented ? 14 : 11, weight: .medium))
                    .foregroundStyle(accented ? Theme.accentText : (hovering ? Color.primary : Color.secondary))
                    .frame(width: accented ? 32 : 22, height: 22)
                    .background(accented ? Theme.accent.opacity(hovering ? 0.20 : 0.10) :
                                    Color.primary.opacity(hovering ? 0.08 : 0), in: shape)
                    .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct PopoverActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var prominent: Bool = false
    var warning: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26.0, *) {
            let activeTint: Color = warning ? Theme.warningActionBackground
                : (prominent ? Theme.accent : Theme.accent.opacity(0.18))
            let activeForeground: Color = (warning || prominent) ? .white : Theme.accentText
            let foreground = isEnabled ? activeForeground
                : (compact ? Color(nsColor: .disabledControlTextColor) : .secondary)
            let glass: Glass = isEnabled
                ? .regular.tint(activeTint).interactive()
                : .regular.interactive(false)

            configuration.label
                .font(.system(size: compact ? 11 : 13, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 12 : 10)
                .padding(.vertical, compact ? 6 : 7)
                .glassEffect(glass, in: Capsule())
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.62)
                .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.98 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        } else {
            let shape = RoundedRectangle(cornerRadius: Theme.popoverCornerRadius, style: .continuous)
            let activeBackground = warning ? Theme.warningActionBackground : (prominent ? Theme.actionBackground : Theme.accentBg)
            let activeForeground = warning ? Theme.warningActionForeground : (prominent ? Theme.actionForeground : Theme.accentText)
            let background = isEnabled ? activeBackground
                : Color.primary.opacity(compact && prominent ? 0.32 : 0.05)
            let foreground = isEnabled ? activeForeground
                : (compact ? Color(nsColor: .disabledControlTextColor) : .secondary)
            let outline = isEnabled || compact ? Color.clear : Color.primary.opacity(0.08)
            configuration.label
                .font(.system(size: compact ? 11 : 13, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 12 : 10)
                .padding(.vertical, compact ? 6 : 7)
                .background(background, in: shape)
                .overlay { shape.strokeBorder(outline, lineWidth: 1) }
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
