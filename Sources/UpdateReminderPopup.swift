import AppKit
import SwiftUI

final class UpdateReminderPopup {
    private var panel: NSPanel?
    private var motion: UpdateReminderMotion?
    private var model: UpdateReminderModel?
    private var placement: Placement?
    private var timeout: Timer?
    private var onTimeout: (() -> Void)?

    private struct Placement: Equatable {
        let frame: NSRect
        let anchorX: CGFloat

        init?(button: NSStatusBarButton) {
            guard let (anchor, screen) = StatusEffectPanel.anchor(for: button) else { return nil }
            let size = UpdateReminderSurface.size
            let bounds = screen.visibleFrame
            let x = min(max(anchor.midX - size.width / 2, bounds.minX + 6), bounds.maxX - size.width - 6)
            let y = min(anchor.minY, bounds.maxY) - size.height
            frame = NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
            anchorX = anchor.midX - frame.minX
        }
    }

    var isVisible: Bool { panel?.isVisible == true }

    @discardableResult
    func present(from button: NSStatusBarButton,
                 prompt: UpdatePrompt,
                 primaryAction: @escaping () -> Void,
                 cancelDownload: @escaping () -> Void,
                 dismiss: @escaping (_ userInitiated: Bool) -> Void) -> Bool {
        guard let placement = Placement(button: button) else { return false }
        closeImmediately()

        let motion = UpdateReminderMotion(anchorX: placement.anchorX)
        let model = UpdateReminderModel(prompt: prompt)
        let surface = UpdateReminderSurface(
            model: model,
            motion: motion,
            primaryAction: primaryAction,
            cancelDownload: cancelDownload,
            dismiss: { [weak self] in
                self?.dismiss()
                dismiss(true)
            }
        )
        let content = UpdateReminderHostingView(rootView: surface)
        let panel = NSPanel(contentRect: placement.frame,
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "软件更新提醒"
        panel.appearance = NSApp.effectiveAppearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = content
        panel.ignoresMouseEvents = true

        self.panel = panel
        self.motion = motion
        self.model = model
        self.placement = placement
        self.onTimeout = { [weak self] in
            self?.dismiss()
            dismiss(false)
        }

        motion.didFinish = { [weak self, weak panel] closed in
            guard let self, let panel, self.panel === panel else { return }
            if closed {
                self.closeImmediately()
            } else {
                panel.ignoresMouseEvents = false
            }
        }
        panel.orderFrontRegardless()
        guard panel.isVisible else {
            closeImmediately()
            return false
        }

        motion.open()
        updateTimeout(for: prompt)
        return true
    }

    func update(prompt: UpdatePrompt) {
        guard let model else { return }
        let stageChanged = stageCategory(model.prompt.stage) != stageCategory(prompt.stage)
        if model.prompt != prompt {
            model.prompt = prompt
        }
        if stageChanged {
            updateTimeout(for: prompt)
        }
    }

    func align(to button: NSStatusBarButton) {
        guard let panel, motion?.phase != .closing else { return }
        guard let placement = Placement(button: button) else {
            closeImmediately()
            return
        }
        guard placement != self.placement else { return }
        self.placement = placement
        motion?.anchorX = placement.anchorX
        panel.setFrameOrigin(placement.frame.origin)
    }

    func updateAppearance(_ appearance: NSAppearance) {
        panel?.appearance = appearance
    }

    func dismiss(animated: Bool = true) {
        timeout?.invalidate()
        timeout = nil
        guard animated, let panel, let motion else {
            closeImmediately()
            return
        }
        panel.ignoresMouseEvents = true
        motion.close(at: Date())
    }

    private func updateTimeout(for prompt: UpdatePrompt) {
        timeout?.invalidate()
        timeout = nil
        guard prompt.isDismissible else { return }
        let timer = Timer(timeInterval: 60, repeats: false) { [weak self] _ in
            self?.onTimeout?()
        }
        RunLoop.main.add(timer, forMode: .common)
        timeout = timer
    }

    private func stageCategory(_ stage: UpdatePrompt.Stage) -> Int {
        switch stage {
        case .available: return 0
        case .downloading: return 1
        case .extracting: return 2
        case .readyToRelaunch: return 3
        case .installing: return 4
        }
    }

    private func closeImmediately() {
        timeout?.invalidate()
        timeout = nil
        onTimeout = nil
        panel?.close()
        panel = nil
        motion = nil
        model = nil
        placement = nil
    }
}

private final class UpdateReminderModel: ObservableObject {
    @Published var prompt: UpdatePrompt

    init(prompt: UpdatePrompt) {
        self.prompt = prompt
    }
}

private final class UpdateReminderHostingView: NSHostingView<UpdateReminderSurface> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class UpdateReminderMotion: ObservableObject {
    enum Phase {
        case hidden, opening, open, closing
    }

    @Published private(set) var phase = Phase.hidden
    @Published var anchorX: CGFloat
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var didFinish: ((Bool) -> Void)?

    private var firstFrame: Date?
    private var closingFrom: CGFloat = 1

    init(anchorX: CGFloat) { self.anchorX = anchorX }

    var isAnimating: Bool { phase == .opening || phase == .closing }

    private var duration: TimeInterval {
        if phase == .opening { return reduceMotion ? 0.16 : 0.40 }
        return reduceMotion ? 0.12 : 0.27
    }

    func open() { phase = .opening }

    func close(at date: Date) {
        guard phase != .closing else { return }
        closingFrom = progress(at: date)
        if closingFrom == 0 {
            didFinish?(true)
            return
        }
        firstFrame = nil
        phase = .closing
    }

    func progress(at date: Date) -> CGFloat {
        switch phase {
        case .hidden: return 0
        case .open: return 1
        case .opening, .closing:
            let elapsed = firstFrame.map { date.timeIntervalSince($0) } ?? 0
            let t = min(max(elapsed / duration, 0), 1)
            return phase == .opening ? 1 - pow(1 - t, 3) : closingFrom * (1 - pow(t, 2.4))
        }
    }

    func advance(to date: Date) {
        guard isAnimating else { return }
        guard let firstFrame else {
            self.firstFrame = date
            return
        }
        guard date.timeIntervalSince(firstFrame) >= duration else { return }
        let closed = phase == .closing
        phase = closed ? .hidden : .open
        self.firstFrame = nil
        didFinish?(closed)
    }
}

private struct UpdateReminderSurface: View {
    static let cardSize = CGSize(width: 300, height: 58)
    static let topGap: CGFloat = 5
    static let shadowInset: CGFloat = 12
    static let size = CGSize(width: cardSize.width + 2 * shadowInset,
                             height: topGap + cardSize.height + shadowInset)

    @ObservedObject var model: UpdateReminderModel
    @ObservedObject var motion: UpdateReminderMotion
    let primaryAction: () -> Void
    let cancelDownload: () -> Void
    let dismiss: () -> Void

    var body: some View {
        TimelineView(.animation(paused: !motion.isAnimating)) { timeline in
            UpdateReminderCard(
                prompt: model.prompt,
                primaryAction: primaryAction,
                cancelDownload: cancelDownload,
                dismiss: dismiss
            )
            .frame(width: Self.cardSize.width, height: Self.cardSize.height)
            .modifier(UpdateReminderReveal(progress: motion.progress(at: timeline.date), anchorX: motion.anchorX,
                                           phase: motion.phase, reduceMotion: motion.reduceMotion))
            .onChange(of: timeline.date, initial: true) { _, date in motion.advance(to: date) }
        }
    }
}

private struct UpdateReminderReveal: ViewModifier {
    let progress: CGFloat
    let anchorX: CGFloat
    let phase: UpdateReminderMotion.Phase
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let opening = min(max(progress, 0), 1)
        let shapeProgress = reduceMotion ? 1 : opening
        let size = UpdateReminderSurface.cardSize
        let canvas = UpdateReminderSurface.size
        let inset = UpdateReminderSurface.shadowInset
        let spread = 1 - pow(1 - shapeProgress, 1.4)
        let width = 28 + (size.width - 28) * spread
        let height = 10 + (size.height - 10) * shapeProgress
        let startCenter = min(max(anchorX, inset + 14), inset + size.width - 14)
        let center = startCenter + (inset + size.width / 2 - startCenter) * spread
        let top = 1 + (UpdateReminderSurface.topGap - 1) * shapeProgress
        let left = center - width / 2
        let outline = RoundedRectangle(cornerRadius: 5 + 13 * shapeProgress, style: .continuous)
        let contentProgress = reduceMotion ? 1 : min(max((opening - 0.50) / 0.43, 0), 1)
        let initialOpacity = phase == .opening ? 0.12 : 0
        let shellOpacity = reduceMotion ? opening : min(initialOpacity + opening * 2.6, 1)
        let blur = phase == .closing && !reduceMotion ? 3 * min((1 - opening) / 0.45, 1) : 0

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: height)
                .liquidGlassCard(.regular, in: outline) {
                    outline.fill(.regularMaterial)
                }
                .shadow(color: .black.opacity(0.20 * shapeProgress), radius: 7, y: 3)
                .offset(x: left, y: top)

            content
                .blur(radius: blur)
                .opacity(contentProgress)
                .offset(x: inset, y: UpdateReminderSurface.topGap - 3 * (1 - contentProgress))
                .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
                .mask(alignment: .topLeading) {
                    outline
                        .frame(width: width, height: height)
                        .offset(x: left, y: top)
                }
                .zIndex(1)
        }
        .opacity(shellOpacity)
    }
}

private struct UpdateReminderCard: View {
    let prompt: UpdatePrompt
    let primaryAction: () -> Void
    let cancelDownload: () -> Void
    let dismiss: () -> Void

    private var iconName: String {
        switch prompt.stage {
        case .available, .downloading: return "arrow.down.circle"
        case .extracting: return "shippingbox"
        case .readyToRelaunch: return "checkmark.circle"
        case .installing: return "arrow.triangle.2.circlepath"
        }
    }

    private var titleText: String {
        switch prompt.stage {
        case .available: return "发现新版本 \(prompt.displayVersion)"
        case .downloading: return "正在下载 \(prompt.displayVersion)"
        case .extracting: return "正在准备 \(prompt.displayVersion)"
        case .readyToRelaunch: return "新版本 \(prompt.displayVersion) 已就绪"
        case .installing: return "正在更新至 \(prompt.displayVersion)"
        }
    }

    private var accentTint: Color {
        switch prompt.stage {
        case .readyToRelaunch: return Color(nsColor: .adaptive(light: NSColor(hex: 0x158F4B), dark: NSColor(hex: 0x30C973)))
        default: return Color(nsColor: .adaptive(light: NSColor(hex: 0x0071E3), dark: NSColor(hex: 0x2997FF)))
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accentTint)
                .frame(width: 28, height: 28)
                .background(accentTint.opacity(0.15), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(accentTint.opacity(0.24), lineWidth: 0.75)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(Typo.strong(12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)

                subtitleView
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingControls
        }
        .padding(.horizontal, 11)
    }

    @ViewBuilder
    private var subtitleView: some View {
        switch prompt.stage {
        case .available(let isPreview):
            Text((isPreview ? "预览 · " : "") + "当前 \(SoftwareUpdater.displayVersion)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)

        case .downloading(let progress):
            progressRow(progress: progress, fallback: "连接中…")

        case .extracting(let progress):
            progressRow(progress: progress, fallback: "校验中…")

        case .readyToRelaunch(let isPreview):
            Text((isPreview ? "预览 · " : "") + "重启后生效")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

        case .installing:
            Text("即将重新启动…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func progressRow(progress: Double?, fallback: String) -> some View {
        HStack(spacing: 6) {
            if let progress {
                GeometryReader { geo in
                    let clamped = min(max(progress, 0), 1)
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(accentTint)
                                .frame(width: max(3, geo.size.width * clamped))
                        }
                }
                .frame(height: 4)
                .frame(maxWidth: 88)

                Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else {
                Text(fallback)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var trailingControls: some View {
        switch prompt.stage {
        case .available:
            HStack(spacing: 7) {
                Button("立即更新", action: primaryAction)
                    .buttonStyle(UpdateActionButtonStyle(tone: .blue))
                    .fixedSize()
                IconButton(symbol: "xmark", help: "稍后提醒", size: 24, action: dismiss)
            }

        case .downloading:
            Button("取消", action: cancelDownload)
                .buttonStyle(UpdateActionButtonStyle(tone: .secondary))
                .fixedSize()

        case .extracting, .installing:
            ProgressView()
                .controlSize(.small)
                .frame(width: 24, height: 24)
                .accessibilityLabel("正在处理更新")

        case .readyToRelaunch:
            HStack(spacing: 7) {
                Button("重启更新", action: primaryAction)
                    .buttonStyle(UpdateActionButtonStyle(tone: .green))
                    .fixedSize()
                IconButton(symbol: "xmark", help: "稍后安装", size: 24, action: dismiss)
            }
        }
    }
}

private struct UpdateActionButtonStyle: ButtonStyle {
    enum Tone {
        case blue, green, secondary
    }

    let tone: Tone

    func makeBody(configuration: Configuration) -> some View {
        UpdateActionButtonContent(label: configuration.label, tone: tone, isPressed: configuration.isPressed)
    }
}

private struct UpdateActionButtonContent<Label: View>: View {
    let label: Label
    let tone: UpdateActionButtonStyle.Tone
    let isPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var gradientColors: [Color] {
        switch tone {
        case .blue:
            return hovering
                ? [Color(nsColor: NSColor(hex: 0x2B97FF)), Color(nsColor: NSColor(hex: 0x0A74F0))]
                : [Color(nsColor: NSColor(hex: 0x1A8CFF)), Color(nsColor: NSColor(hex: 0x0068E6))]
        case .green:
            return hovering
                ? [Color(nsColor: NSColor(hex: 0x29C46B)), Color(nsColor: NSColor(hex: 0x189C51))]
                : [Color(nsColor: NSColor(hex: 0x20B35E)), Color(nsColor: NSColor(hex: 0x138C47))]
        case .secondary:
            return [Color.primary.opacity(hovering ? 0.14 : 0.09)]
        }
    }

    private var shadowColor: Color {
        switch tone {
        case .blue: return Color(nsColor: NSColor(hex: 0x0068E6)).opacity(0.28)
        case .green: return Color(nsColor: NSColor(hex: 0x138C47)).opacity(0.28)
        case .secondary: return .clear
        }
    }

    var body: some View {
        let isPrimary = tone != .secondary
        label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isPrimary ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                if isPrimary {
                    Capsule()
                        .fill(.linearGradient(colors: gradientColors, startPoint: .top, endPoint: .bottom))
                } else {
                    Capsule()
                        .fill(gradientColors[0])
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: isPrimary
                                ? [.white.opacity(0.34), .white.opacity(0.06)]
                                : [Color.primary.opacity(0.14), Color.primary.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: shadowColor, radius: 5, y: 2)
            .contentShape(Capsule())
            .brightness(isPressed ? -0.08 : 0)
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
            .onHover { hovering = $0 }
    }
}
