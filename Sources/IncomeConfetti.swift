import AppKit
import QuartzCore

/// 短暂、透明且不接收鼠标的窗口；结束后立即移除窗口和粒子图层。
final class IncomeConfetti {
    private var panel: NSPanel?
    private var stopEmission: DispatchWorkItem?
    private var cleanup: DispatchWorkItem?
    private var lastShownAt: CFTimeInterval?

    func present(from button: NSStatusBarButton) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              panel == nil,
              let (anchor, screen) = StatusEffectPanel.anchor(for: button) else { return }
        let now = CACurrentMediaTime()
        if let lastShownAt, now - lastShownAt < 3 { return }

        let width = min(420, screen.frame.width)
        let height = min(340, screen.frame.height)
        let x = min(max(anchor.midX - width / 2, screen.frame.minX), screen.frame.maxX - width)
        let y = max(screen.frame.minY, anchor.minY - height + 4)
        show(in: NSRect(x: x, y: y, width: width, height: height),
             origin: NSPoint(x: anchor.midX - x, y: anchor.minY - y + 2),
             scale: screen.backingScaleFactor)
        lastShownAt = now
    }

    private func show(in frame: NSRect, origin: NSPoint, scale: CGFloat) {
        let panel = StatusEffectPanel(frame: frame)

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        let emitter = CAEmitterLayer()
        emitter.frame = view.bounds
        emitter.contentsScale = scale
        emitter.emitterPosition = origin
        emitter.emitterShape = .point
        emitter.beginTime = CACurrentMediaTime()
        emitter.renderMode = .unordered
        emitter.emitterCells = Theme.effectColors.enumerated().map { index, color in
            let cell = CAEmitterCell()
            cell.contents = Self.piece(color: color, width: index % 2 == 0 ? 8 : 5, scale: scale)
            cell.contentsScale = scale
            cell.birthRate = 65
            cell.lifetime = 1.3
            cell.lifetimeRange = 0.15
            cell.velocity = 155
            cell.velocityRange = 45
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = .pi * 0.8
            cell.yAcceleration = -130
            cell.spin = 4
            cell.spinRange = 6
            cell.scale = 1
            cell.scaleRange = 0.35
            cell.alphaSpeed = -0.85
            return cell
        }
        view.layer?.addSublayer(emitter)
        self.panel = panel
        panel.orderFrontRegardless()

        let stop = DispatchWorkItem { [weak emitter] in emitter?.birthRate = 0 }
        stopEmission = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: stop)
        let finish = DispatchWorkItem { [weak self] in self?.cancel() }
        cleanup = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9, execute: finish)
    }

    func cancel() {
        stopEmission?.cancel()
        cleanup?.cancel()
        stopEmission = nil
        cleanup = nil
        panel?.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private static func piece(color: NSColor, width: Int, scale: CGFloat) -> CGImage? {
        let width = Int(CGFloat(width) * scale)
        let height = Int(4 * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

final class StatusEffectPanel: NSPanel {
    convenience init(frame: NSRect) {
        self.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        setAccessibilityElement(false)
    }

    static func anchor(for button: NSStatusBarButton) -> (NSRect, NSScreen)? {
        guard let window = button.window, window.isVisible, let screen = window.screen else { return nil }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        return anchor.intersects(screen.frame) ? (anchor, screen) : nil
    }
}
