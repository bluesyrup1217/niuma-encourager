import AppKit
import SwiftUI

final class PunchReminderPopup {
    private var panel: NSPanel?
    private var motion: PunchReminderMotion?
    private var model: PunchReminderModel?
    private var placement: Placement?

    private struct Placement: Equatable {
        let frame: NSRect
        let anchorX: CGFloat

        init?(button: NSStatusBarButton) {
            guard let (anchor, screen) = StatusEffectPanel.anchor(for: button) else { return nil }
            let size = PunchReminderSurface.size
            let bounds = screen.visibleFrame
            let x = min(max(anchor.midX - size.width / 2, bounds.minX + 6), bounds.maxX - size.width - 6)
            let y = min(anchor.minY, bounds.maxY) - size.height
            frame = NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
            anchorX = anchor.midX - frame.minX
        }
    }

    var isVisible: Bool { panel?.isVisible == true }

    @discardableResult
    func present(from button: NSStatusBarButton, kind: PunchReminder.Kind, minutes: Int,
                 warning: Bool = false, punch: (() -> Void)? = nil, dismiss: (() -> Void)? = nil) -> Bool {
        guard let placement = Placement(button: button) else { return false }
        closeImmediately()
        let motion = PunchReminderMotion(anchorX: placement.anchorX)
        let model = PunchReminderModel(warning: warning)
        let surface = PunchReminderSurface(
            kind: kind, minutes: minutes, isPreview: punch == nil, model: model, motion: motion,
            punch: { [weak self] in
                guard let self, self.motion?.phase != .closing else { return }
                self.dismiss()
                punch?()
            },
            dismiss: { [weak self] in
                guard let self, self.motion?.phase != .closing else { return }
                self.dismiss()
                dismiss?()
            }
        )
        let content = PunchReminderHostingView(rootView: surface)
        let panel = NSPanel(contentRect: placement.frame,
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "打卡提醒"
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
        return true
    }

    func update(warning: Bool) {
        guard let model, model.warning != warning else { return }
        model.warning = warning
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
        guard animated, let panel, let motion else {
            closeImmediately()
            return
        }
        panel.ignoresMouseEvents = true
        motion.close(at: Date())
    }

    private func closeImmediately() {
        panel?.close()
        panel = nil
        motion = nil
        model = nil
        placement = nil
    }
}

private final class PunchReminderModel: ObservableObject {
    @Published var warning: Bool

    init(warning: Bool) {
        self.warning = warning
    }
}

private final class PunchReminderHostingView: NSHostingView<PunchReminderSurface> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PunchReminderMotion: ObservableObject {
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
        // 冷启动时等到视图真正收到首帧，再开始计时。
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

private struct PunchReminderSurface: View {
    static let cardSize = CGSize(width: 256, height: 56)
    static let topGap: CGFloat = 5
    static let shadowInset: CGFloat = 12
    static let size = CGSize(width: cardSize.width + 2 * shadowInset,
                             height: topGap + cardSize.height + shadowInset)

    let kind: PunchReminder.Kind
    let minutes: Int
    let isPreview: Bool
    @ObservedObject var model: PunchReminderModel
    @ObservedObject var motion: PunchReminderMotion
    let punch: () -> Void
    let dismiss: () -> Void

    var body: some View {
        TimelineView(.animation(paused: !motion.isAnimating)) { timeline in
            PunchReminderCard(
                kind: kind,
                minutes: minutes,
                isPreview: isPreview,
                warning: model.warning,
                punch: punch,
                dismiss: dismiss
            )
            .frame(width: Self.cardSize.width, height: Self.cardSize.height)
            .modifier(PunchReminderReveal(progress: motion.progress(at: timeline.date), anchorX: motion.anchorX,
                                          phase: motion.phase, reduceMotion: motion.reduceMotion))
            .onChange(of: timeline.date, initial: true) { _, date in motion.advance(to: date) }
        }
    }
}

private struct PunchReminderReveal: ViewModifier {
    let progress: CGFloat
    let anchorX: CGFloat
    let phase: PunchReminderMotion.Phase
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let opening = min(max(progress, 0), 1)
        let shapeProgress = reduceMotion ? 1 : opening
        let size = PunchReminderSurface.cardSize
        let canvas = PunchReminderSurface.size
        let inset = PunchReminderSurface.shadowInset
        let spread = 1 - pow(1 - shapeProgress, 1.4)
        let width = 28 + (size.width - 28) * spread
        let height = 10 + (size.height - 10) * shapeProgress
        let startCenter = min(max(anchorX, inset + 14), inset + size.width - 14)
        let center = startCenter + (inset + size.width / 2 - startCenter) * spread
        let top = 1 + (PunchReminderSurface.topGap - 1) * shapeProgress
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
                .offset(x: inset, y: PunchReminderSurface.topGap - 3 * (1 - contentProgress))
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

private struct PunchReminderCard: View {
    let kind: PunchReminder.Kind
    let minutes: Int
    let isPreview: Bool
    let warning: Bool
    let punch: () -> Void
    let dismiss: () -> Void

    var body: some View {
        let clockIn = kind == .clockIn
        let isWarning = !clockIn && warning
        let iconTint = isWarning
            ? Color(nsColor: .adaptive(light: NSColor(hex: 0xC45852), dark: NSColor(hex: 0xE2726B)))
            : Color(nsColor: .adaptive(light: NSColor(hex: 0x0071E3), dark: NSColor(hex: 0x2997FF)))

        HStack(spacing: 9) {
            Image(systemName: clockIn ? "clock" : "rectangle.portrait.and.arrow.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 28, height: 28)
                .background(iconTint.opacity(0.15), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(iconTint.opacity(0.24), lineWidth: 0.75)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(clockIn ? "上班了吗？" : "下班了吗？")
                    .font(Typo.strong(13))
                    .accessibilityAddTraits(.isHeader)
                Text((isPreview ? "预览 · " : "") + Fmt.clock(minutes))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
            Spacer(minLength: 0)

            HStack(spacing: 7) {
                Button(clockIn ? "上班打卡" : "下班打卡", action: punch)
                    .buttonStyle(FloatingActionButtonStyle(tone: isWarning ? .warning : .blue))
                    .fixedSize()
                IconButton(symbol: "xmark", help: "关闭打卡提醒", size: 24, action: dismiss)
            }
        }
        .padding(.horizontal, 11)
    }
}
