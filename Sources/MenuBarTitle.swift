import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// 菜单栏标题中的数字以从右向左的位置作为身份，进位时只翻动变化的数字。
final class MenuBarTitleModel: ObservableObject {
    @Published var title = ""
    @Published var isPrivate = false
    @Published var moyuRunning = false
    @Published var introRollStart: Date?
    @Published var displayState = WorkDisplayState.status(.restDay)
}

enum MenuBarIntroRoll {
    static let duration: TimeInterval = 2

    static func position(for digit: Int, slot: Int, elapsed: TimeInterval) -> Double {
        let stopTime = duration - min(Double(slot) * 0.055, 0.32)
        let progress = min(max(elapsed / stopTime, 0), 1)
        let travel = Double(30 + slot % 5)
        return Double(digit + 40) - travel * pow(1 - progress, 2)
    }
}

private struct MenuBarCharacter: Identifiable {
    let id: Int
    let value: String
    let isDigit: Bool
    var width: CGFloat {
        isDigit ? MenuBarTitleLayout.digitWidth : MenuBarTitleLayout.textWidth(value)
    }

    static func slots(in text: String) -> [Self] {
        let count = text.count
        return text.enumerated().map { index, value in
            Self(id: count - index - 1, value: String(value), isDigit: Fmt.isMenuBarDigit(value))
        }
    }
}

private struct MenuBarReference {
    let prefix: String
    let characters: [MenuBarCharacter]
    let isPositive: Bool

    var width: CGFloat {
        MenuBarTitleLayout.textWidth(prefix) + characters.reduce(0) { $0 + $1.width }
    }

    init?(_ suffix: String) {
        guard suffix.hasPrefix(" +¥") || suffix.hasPrefix(" −¥") else { return nil }
        prefix = String(suffix.prefix(3))
        characters = MenuBarCharacter.slots(in: String(suffix.dropFirst(3)))
        isPositive = suffix.hasPrefix(" +¥")
    }
}

struct MenuBarTitleLayout {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    static let digitWidth = ceil(("0" as NSString).size(withAttributes: [.font: font]).width)

    static func textWidth(_ text: String) -> CGFloat {
        text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    let prefix: String
    let numberPrefix: String
    fileprivate let characters: [MenuBarCharacter]
    fileprivate let reference: MenuBarReference?
    let suffix: String
    let plainTitle: String?
    let leadingEmoji: Character?

    var width: CGFloat {
        if let plainTitle { return Self.textWidth(plainTitle) }
        return Self.textWidth(prefix) + amountWidth
    }

    var blurInset: CGFloat { plainTitle == nil || leadingEmoji != nil ? MenuBarBlurredText.amountInset : 0 }

    var displayWidth: CGFloat { width + blurInset * 2 }
    var showsAmount: Bool { numberPrefix.contains("¥") }

    var referenceIsPositive: Bool? { reference?.isPositive }

    var amountWidth: CGFloat {
        Self.textWidth(numberPrefix) + (reference?.width ?? Self.textWidth(suffix))
            + characters.reduce(0) { $0 + $1.width }
    }

    init(_ title: String) {
        leadingEmoji = AppSettings.leadingEmoji(in: title)
        guard let start = title.firstIndex(where: Fmt.isMenuBarDigit) else {
            prefix = ""; numberPrefix = ""; characters = []; suffix = ""; reference = nil; plainTitle = title
            return
        }
        let end = title[start...].firstIndex {
            !Fmt.isMenuBarDigit($0) && $0 != "." && $0 != "," && $0 != ":"
        } ?? title.endIndex
        plainTitle = nil
        let leading = title[..<start]
        if let currency = leading.lastIndex(of: "¥") {
            var amountStart = currency
            if currency != title.startIndex {
                let preceding = title.index(before: currency)
                if title[preceding] == "−" || title[preceding] == "+" { amountStart = preceding }
            }
            prefix = String(title[..<amountStart])
            numberPrefix = String(title[amountStart..<start])
        } else {
            prefix = String(leading)
            numberPrefix = ""
        }
        characters = MenuBarCharacter.slots(in: String(title[start..<end]))
        suffix = String(title[end...])
        reference = MenuBarReference(suffix)
    }
}

enum MenuBarBlurredText {
    static let amountInset: CGFloat = 2

    private static let imagePadding: CGFloat = 7
    private static let blurRadius: CGFloat = 2.2
    private static let context = CIContext(options: [.useSoftwareRenderer: true])
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    static func image(_ text: String, width: CGFloat, asTemplate: Bool = true) -> NSImage {
        let key = "\(width)|\(asTemplate)|\(text)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let size = NSSize(width: width + imagePadding * 2, height: 24)
        let image = NSImage(size: size)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: MenuBarTitleLayout.font, .foregroundColor: NSColor.white
        ]
        let string = text as NSString
        let textSize = string.size(withAttributes: attributes)
        for scale in [1, 2] {
            guard let bitmapContext = CGContext(data: nil, width: Int(size.width) * scale,
                                               height: Int(size.height) * scale, bitsPerComponent: 8,
                                               bytesPerRow: 0, space: colorSpace,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            bitmapContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmapContext, flipped: false)
            string.draw(at: NSPoint(x: (size.width - textSize.width) / 2,
                                    y: (size.height - textSize.height) / 2),
                        withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()

            guard let bitmap = bitmapContext.makeImage() else { continue }
            let source = CIImage(cgImage: bitmap)
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = source
            filter.radius = Float(blurRadius * CGFloat(scale))
            // 菜单栏副本只接收已经模糊的像素。
            guard let output = filter.outputImage,
                  let blurred = context.createCGImage(output, from: source.extent) else { continue }
            let representation = NSBitmapImageRep(cgImage: blurred)
            representation.size = size
            image.addRepresentation(representation)
        }

        image.isTemplate = asTemplate
        cache.setObject(image, forKey: key)
        return image
    }
}

private struct MenuBarRollEffect: ViewModifier {
    let offset: CGFloat
    let blur: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content.offset(y: offset).blur(radius: blur).opacity(opacity)
    }
}

private struct MenuBarFocusFade: AnimatableModifier {
    let title: String
    let layout: MenuBarTitleLayout
    var visibility: Double

    var animatableData: Double {
        get { visibility }
        set { visibility = newValue }
    }

    func body(content: Content) -> some View {
        let progress = min(max(visibility, 0), 1)
        return content
            .opacity(progress * progress)
            .overlay {
                if progress > 0 && progress < 1 {
                    blurredTitle.opacity(1.4 * progress * (1 - progress))
                }
            }
    }

    // 菜单栏副本可以直接绘制预先模糊的像素，过渡期间始终保留普通文字。
    private var blurredTitle: some View {
        let emoji = layout.leadingEmoji.map(String.init)
        let emojiWidth = emoji.map(MenuBarTitleLayout.textWidth) ?? 0
        let text = emoji == nil ? title : String(title.dropFirst())
        return HStack(spacing: 0) {
            if let emoji {
                blurred(emoji, width: emojiWidth, asTemplate: false)
            }
            if !text.isEmpty {
                blurred(text, width: max(0, layout.width - emojiWidth), asTemplate: true)
            }
        }
    }

    private func blurred(_ text: String, width: CGFloat, asTemplate: Bool) -> some View {
        Image(nsImage: MenuBarBlurredText.image(text, width: width, asTemplate: asTemplate))
            .renderingMode(asTemplate ? .template : .original)
            .fixedSize()
            .frame(width: width, height: 18)
    }
}

private extension AnyTransition {
    static func menuBarRoll(blur: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: MenuBarRollEffect(offset: 3, blur: blur, opacity: 0),
                identity: MenuBarRollEffect(offset: 0, blur: 0, opacity: 1)
            ),
            removal: .modifier(
                active: MenuBarRollEffect(offset: -3, blur: blur, opacity: 0),
                identity: MenuBarRollEffect(offset: 0, blur: 0, opacity: 1)
            )
        )
    }
}

struct MenuBarTitleView: View {
    static let stateTransitionDuration: TimeInterval = 0.32

    @ObservedObject var model: MenuBarTitleModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var fadeTransition: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    var body: some View {
        let parts = MenuBarTitleLayout(model.title)
        ZStack {
            titleContents(parts)
                .id(model.displayState)
                .transition(stateTransition(parts))
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: Self.stateTransitionDuration), value: model.displayState)
        .font(Font(MenuBarTitleLayout.font))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityHidden(true)
    }

    private func stateTransition(_ layout: MenuBarTitleLayout) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        guard !model.isPrivate else { return .opacity }
        return .modifier(active: MenuBarFocusFade(title: model.title, layout: layout, visibility: 0),
                         identity: MenuBarFocusFade(title: model.title, layout: layout, visibility: 1))
    }

    private func titleContents(_ parts: MenuBarTitleLayout) -> some View {
        Group {
            if parts.plainTitle == nil {
                HStack(spacing: 0) {
                    leadingText(parts.prefix, emoji: parts.leadingEmoji)
                    ZStack {
                        titleAmount(parts)
                            .id(model.isPrivate)
                            .transition(.opacity)
                    }
                    .animation(fadeTransition, value: model.isPrivate)
                }
            } else {
                leadingText(model.title, emoji: parts.leadingEmoji)
            }
        }
        .padding(.horizontal, parts.blurInset)
    }

    @ViewBuilder
    private func leadingText(_ text: String, emoji: Character?) -> some View {
        let width = MenuBarTitleLayout.textWidth(text)
        if let emoji, !text.isEmpty {
            let glyph = String(emoji)
            let emojiWidth = MenuBarTitleLayout.textWidth(glyph)
            HStack(spacing: 0) {
                ZStack {
                    if model.isPrivate {
                        Image(nsImage: MenuBarBlurredText.image(glyph, width: emojiWidth, asTemplate: false))
                            .renderingMode(.original)
                            .fixedSize()
                            .transition(.opacity)
                    } else {
                        Text(glyph)
                            .fixedSize()
                            .id(emoji)
                            .transition(.opacity)
                    }
                }
                .animation(model.isPrivate ? nil : fadeTransition, value: emoji)
                .frame(width: emojiWidth, height: 18)
                .animation(fadeTransition, value: model.isPrivate)
                if text.count > 1 {
                    Text(String(text.dropFirst()))
                        .fixedSize()
                        .frame(width: max(0, width - emojiWidth), alignment: .leading)
                }
            }
        } else {
            Text(text)
                .fixedSize()
                .frame(width: width)
        }
    }

    private func titleAmount(_ parts: MenuBarTitleLayout) -> some View {
        let showsRainbow = model.moyuRunning && !model.isPrivate
        let introStart = parts.showsAmount && !model.isPrivate && !reduceMotion ? model.introRollStart : nil
        let animates = (showsRainbow && !reduceMotion) || introStart != nil
        return TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animates)) { timeline in
            let phase = showsRainbow ? (reduceMotion ? 0.25 : MoyuRainbow.phase(at: timeline.date)) : nil
            amount(parts, isPrivate: model.isPrivate, rainbowPhase: phase,
                   introElapsed: introStart.map { timeline.date.timeIntervalSince($0) })
        }
    }

    private func amount(_ parts: MenuBarTitleLayout, isPrivate: Bool, rainbowPhase: Double?,
                        introElapsed: TimeInterval?) -> some View {
        HStack(spacing: 0) {
            amountText(parts.numberPrefix, width: MenuBarTitleLayout.textWidth(parts.numberPrefix), isPrivate: isPrivate)
            ForEach(parts.characters) { character in
                Group {
                    if let introElapsed, character.isDigit, let target = character.value.first?.wholeNumberValue {
                        introDigit(character, target: target, elapsed: introElapsed)
                    } else {
                        amountCharacter(character, isPrivate: isPrivate)
                    }
                }
                .foregroundStyle(digitColor(character, count: parts.characters.count, phase: rainbowPhase))
            }
            Group {
                if let reference = parts.reference {
                    HStack(spacing: 0) {
                        rollingText(reference.prefix, width: MenuBarTitleLayout.textWidth(reference.prefix),
                                    isPrivate: isPrivate)
                        ForEach(reference.characters) { character in
                            amountCharacter(character, isPrivate: isPrivate)
                        }
                    }
                    .foregroundStyle(isPrivate ? .primary : (reference.isPositive ? Theme.referenceCredit : Theme.referenceCost))
                    .transition(reduceMotion ? .identity : .menuBarRoll(blur: isPrivate ? 0 : 1.4))
                } else {
                    amountText(parts.suffix, width: MenuBarTitleLayout.textWidth(parts.suffix), isPrivate: isPrivate)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: parts.reference != nil)
        }
    }

    private func digitColor(_ character: MenuBarCharacter, count: Int, phase: Double?) -> Color {
        guard character.isDigit, let phase else { return .primary }
        // 从右侧编号，色相随时间增加时，相同的颜色向右移动。
        let hue = (1 + phase + Double(character.id) / Double(count)).truncatingRemainder(dividingBy: 1)
        return colorScheme == .dark
            ? Color(hue: hue, saturation: 0.42, brightness: 1)
            : Color(hue: hue, saturation: 0.83, brightness: 0.44)
    }

    @ViewBuilder
    private func amountCharacter(_ character: MenuBarCharacter, isPrivate: Bool) -> some View {
        if character.isDigit {
            rollingText(character.value, width: character.width, isPrivate: isPrivate)
        } else {
            amountText(character.value, width: character.width, isPrivate: isPrivate)
        }
    }

    @ViewBuilder
    private func rollingText(_ text: String, width: CGFloat, isPrivate: Bool) -> some View {
        let roll = ZStack {
            amountText(text, width: width, isPrivate: isPrivate)
                .id(text)
                .transition(reduceMotion ? .identity : .menuBarRoll(blur: isPrivate ? 0 : 1.4))
        }
        .frame(width: width, height: 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: text)
        if isPrivate { roll } else { roll.clipped() }
    }

    private func introDigit(_ character: MenuBarCharacter, target: Int, elapsed: TimeInterval) -> some View {
        let position = MenuBarIntroRoll.position(for: target, slot: character.id, elapsed: elapsed)
        let row = Int(position)
        let height: CGFloat = 18
        return VStack(spacing: 0) {
            Text(String(row % 10)).frame(height: height)
            Text(String((row + 1) % 10)).frame(height: height)
        }
        .frame(width: character.width, height: height * 2)
        .offset(y: -height * (position - Double(row)))
        .blur(radius: 0.8 * max(0, 1 - elapsed / 1.1))
        .frame(height: height, alignment: .top)
        .clipped()
    }

    @ViewBuilder
    private func amountText(_ text: String, width: CGFloat, isPrivate: Bool) -> some View {
        if isPrivate && !text.isEmpty {
            Image(nsImage: MenuBarBlurredText.image(text, width: width))
                .renderingMode(.template)
                .fixedSize()
                .frame(width: width, height: 18)
        } else {
            Text(text)
                .fixedSize()
                .frame(width: width)
        }
    }
}

/// 让系统状态栏按钮继续接收左右键和悬停事件。
final class MenuBarHostingView: NSHostingView<MenuBarTitleView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
