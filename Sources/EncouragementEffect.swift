import AppKit
import SwiftUI

final class EncouragementEffect {
    private var panel: StatusEffectPanel?

    func present(from button: NSStatusBarButton, subtitle: String) {
        guard panel == nil, let (anchor, screen) = StatusEffectPanel.anchor(for: button) else { return }
        let size = EncouragementBurst.size
        let x = min(max(anchor.midX - size.width / 2, screen.frame.minX), screen.frame.maxX - size.width)
        let y = min(anchor.minY, screen.visibleFrame.maxY) - size.height
        let frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
        let panel = StatusEffectPanel(frame: frame)
        panel.appearance = NSApp.effectiveAppearance
        panel.contentView = NSHostingView(rootView: EncouragementBurst(originX: anchor.midX - x, subtitle: subtitle) { [weak self] in
            self?.cancel()
        })
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func cancel() {
        panel?.close()
        panel = nil
    }
}

private struct EncouragementBurst: View {
    static let size = NSSize(width: 400, height: 232)

    let originX: CGFloat
    let subtitle: String
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var ignition: Date?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let ignition, !reduceMotion {
                ElectricSparks(ignition: ignition, origin: CGPoint(x: originX, y: 2))
                    .accessibilityHidden(true)
            }
            badge
                .scaleEffect(visible || reduceMotion ? 1 : 0.84, anchor: .top)
                .opacity(visible ? 1 : 0)
                .position(x: min(max(originX, 96), Self.size.width - 96), y: 35)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task {
            ignition = Date()
            withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.28)) { visible = true }
            try? await Task.sleep(for: .seconds(1.3))
            guard !Task.isCancelled else { return }
            ignition = nil
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.18)) { visible = false }
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { dismiss() }
        }
    }

    private var badge: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.actionForeground)
                .frame(width: 31, height: 31)
                .background(.linearGradient(colors: [Theme.accent, Theme.accentText], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("加油！")
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .liquidGlassCard(.regular, tint: Theme.accent.opacity(0.10), in: Capsule()) {
            Capsule().fill(.regularMaterial)
        }
        .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
    }
}

private struct ElectricSparks: View {
    let ignition: Date
    let origin: CGPoint

    private struct Spark {
        let angle: Double
        let distance: Double
        let delay: Double
        let lifetime: Double
        let width: Double
        let color: Color
    }

    private static let sparks: [Spark] = {
        let colors = Theme.effectColors.map { Color(nsColor: $0) }
        return (0..<36).map { index in
            let angle = (.pi * Double(index + 1) / 37) + Double(index % 3 - 1) * 0.035
            return Spark(angle: angle, distance: Double(60 + index * 67 % 124),
                         delay: Double(index * 7 % 13) * 0.013,
                         lifetime: Double(62 + index * 11 % 49) / 100,
                         width: index.isMultiple(of: 4) ? 2.6 : 1.4, color: colors[index % colors.count])
        }
    }()

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(ignition)
            Canvas { context, _ in
                for index in 0..<2 {
                    let progress = (elapsed - Double(index) * 0.1) / 0.58
                    guard (0..<1).contains(progress) else { continue }
                    let radius = 10 + 110 * (1 - pow(1 - progress, 2))
                    var ring = Path()
                    ring.addArc(center: origin, radius: radius, startAngle: .degrees(5), endAngle: .degrees(175),
                                clockwise: false)
                    let color = index == 0 ? Theme.accent : Color(nsColor: .systemCyan)
                    context.stroke(ring, with: .color(color.opacity(0.72 * (1 - progress))), lineWidth: 2)
                }

                for spark in Self.sparks {
                    let progress = (elapsed - spark.delay) / spark.lifetime
                    guard (0..<1).contains(progress) else { continue }
                    let distance = spark.distance * (1 - pow(1 - progress, 2))
                    let tail = min(distance, 25 * (1 - progress) + 3)
                    let dx = cos(spark.angle)
                    let dy = sin(spark.angle)
                    let fall = 26 * progress * progress
                    let tip = CGPoint(x: origin.x + dx * distance, y: origin.y + dy * distance + fall)
                    var streak = Path()
                    streak.move(to: CGPoint(x: tip.x - dx * tail, y: tip.y - dy * tail))
                    streak.addLine(to: CGPoint(x: tip.x - dx * tail * 0.46 - dy * 3,
                                               y: tip.y - dy * tail * 0.46 + dx * 3))
                    streak.addLine(to: tip)
                    let alpha = min(1, progress * 12) * (1 - pow(progress, 2))
                    context.stroke(streak, with: .color(spark.color.opacity(alpha * 0.24)),
                                   style: StrokeStyle(lineWidth: spark.width + 4, lineCap: .round, lineJoin: .round))
                    context.stroke(streak, with: .color(spark.color.opacity(alpha)),
                                   style: StrokeStyle(lineWidth: spark.width, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
