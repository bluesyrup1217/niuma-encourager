import SwiftUI
import AppKit

/// 从 AppKit 层传下来的动作
final class RootActions: ObservableObject {
    var openSettings: () -> Void = {}
    var openPunchCalendar: () -> Void = {}
    var openPunchLedger: () -> Void = {}
    var openWorkExpenseEditor: () -> Void = {}
    var confirmClockOut: (_ confirmed: @escaping () -> Void) -> Void = { _ in }
    var confirmMoyuAddition: (_ minutes: Int, _ confirmed: @escaping () -> Void) -> Void = { _, _ in }
    var editPunchStart: (_ saved: @escaping () -> Void) -> Void = { _ in }
    var closePopover: () -> Void = {}
    var togglePrivacy: () -> Void = {}
    var managePrivacyPassword: () -> Void = {}
    var finishSetup: (_ firstSetup: Bool) -> Void = { _ in }
    var dashboardDisclosureFraction: (() -> Double?)?
}

struct PopoverRoot: View {
    static let width: CGFloat = 340
    var resize: (DashboardResizeRequest) -> Void = { _ in }

    var body: some View {
        DashboardView()
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: Self.width)
            .backgroundPreferenceValue(MoyuRevealGeometry.self) { geometry in
                GeometryReader { proxy in
                    let range = geometry.revealRange(in: proxy)
                    let height = range.map { geometry.expanded ? $0.upperBound : $0.lowerBound }
                        ?? proxy.size.height.rounded(.up)
                    let request = DashboardResizeRequest(height: height, animated: geometry.animated, revealRange: range)
                    Color.clear.onChange(of: request, initial: true) { _, request in resize(request) }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .tint(Theme.accent)
    }
}

struct DashboardResizeRequest: Equatable {
    let height: CGFloat
    let animated: Bool
    let revealRange: ClosedRange<CGFloat>?
}

private struct MoyuRevealGeometry: PreferenceKey {
    var fullBounds: Anchor<CGRect>?
    var visibleBounds: Anchor<CGRect>?
    var expanded = false
    var animated = false

    static let defaultValue = Self()

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        if next.fullBounds != nil || next.visibleBounds != nil { value = next }
    }

    func revealRange(in proxy: GeometryProxy) -> ClosedRange<CGFloat>? {
        guard let fullBounds, let visibleBounds else { return nil }
        let collapsed = proxy.size.height - proxy[visibleBounds].height
        return collapsed.rounded(.up)...(collapsed + proxy[fullBounds].height).rounded(.up)
    }
}

// MARK: - 主面板

struct DashboardView: View {
    static let stateTransitionDuration: TimeInterval = 0.43
    private static let cardHeight: CGFloat = 180
    private static let horizontalPadding: CGFloat = 18
    private static let ledgerTint = Color(nsColor: .adaptive(light: NSColor(hex: 0xEABC4F, alpha: 0.085),
                                                              dark: NSColor(hex: 0xE0AA42, alpha: 0.10)))

    @EnvironmentObject var store: AppStore
    @EnvironmentObject var clock: TickClock
    @EnvironmentObject var actions: RootActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var focusImage: NSImage?

    var body: some View {
        let _ = clock.tick
        let displayState = store.displayState
        let isPrivate = store.privacyMode
        let blurMargin: CGFloat = 12
        let footerHeight: CGFloat = 16
        VStack(alignment: .leading, spacing: 14) {
            header
                .padding(.horizontal, Self.horizontalPadding)

            VStack(alignment: .leading, spacing: 0) {
                animatedDetail(displayState, isPrivate: isPrivate)
                    .padding(.horizontal, Self.horizontalPadding)
                PunchDashboardView(now: store.now, displayState: displayState)
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.top, 8)
                    .padding(.bottom, footerHeight)
                    .background {
                        VStack(spacing: 0) {
                            LinearGradient(stops: [
                                .init(color: Self.ledgerTint.opacity(0), location: 0),
                                .init(color: Self.ledgerTint.opacity(0.18), location: 0.3),
                                .init(color: Self.ledgerTint.opacity(0.82), location: 0.7),
                                .init(color: Self.ledgerTint, location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                            .frame(height: 42)
                            Self.ledgerTint
                        }
                        .padding(.top, -20)
                        .padding(.bottom, -12)
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
                    .overlay(alignment: .bottom) {
                        ModelCredit(animates: clock.dashboardVisible && !reduceMotion && !isPrivate)
                            .frame(height: footerHeight)
                    }
            }
            .padding(blurMargin)
            .blur(radius: isPrivate ? 13 : 0)
            .opacity(isPrivate ? 0.72 : 1)
            .clipped()
            .padding(-blurMargin)
            .disabled(isPrivate)
            .allowsHitTesting(!isPrivate)
            .accessibilityHidden(isPrivate)
            .overlay {
                if isPrivate {
                    PrivacyStamp()
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isPrivate)
        }
        .padding(.top, 16)
    }

    private func animatedDetail(_ displayState: WorkDisplayState, isPrivate: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            stateContent(displayState)
                .id(displayState)
                .transition(reduceMotion ? .identity : .opacity)
        }
        .frame(height: Self.cardHeight, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeInOut(duration: Self.stateTransitionDuration), value: displayState)
        .overlay {
            if let focusImage, !isPrivate {
                Image(nsImage: focusImage)
                    .opacity(0.23)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .task(id: focusImage) {
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.25)) { self.focusImage = nil }
                    }
            }
        }
        .onChange(of: displayState) { _, _ in
            focusImage = reduceMotion || isPrivate ? nil : renderFocusImage(displayState)
        }
        .onChange(of: isPrivate) { _, enabled in
            if enabled { focusImage = nil }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 9) {
            ProfileAvatar(data: store.settings.profile.avatarData, size: 40).equatable()
            Text(store.settings.profile.displayName)
                .font(.system(size: 23, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            Spacer(minLength: 4)
            GlassGroup(spacing: 10) {
                HStack(spacing: 7) {
                    IconButton(symbol: store.privacyMode ? "eye.slash" : "eye",
                               help: store.privacyMode ? "关闭隐私模式" : "开启隐私模式", size: 28,
                               action: actions.togglePrivacy)
                    IconButton(symbol: "gearshape", help: "设置", size: 28) {
                        actions.closePopover()
                        actions.openSettings()
                    }
                }
            }
        }
        .frame(height: 42)
    }

    private func renderFocusImage(_ state: WorkDisplayState) -> NSImage? {
        // 只模糊装饰图层，原生内容始终独立淡入淡出。
        let renderer = ImageRenderer(content: stateContent(state)
            .environmentObject(store)
            .environment(\.colorScheme, colorScheme)
            .frame(width: PopoverRoot.width - Self.horizontalPadding * 2, height: Self.cardHeight,
                   alignment: .topLeading)
            .blur(radius: 5))
        renderer.scale = 2
        return renderer.nsImage
    }

    @ViewBuilder
    private func stateContent(_ state: WorkDisplayState) -> some View {
        switch state {
        case .lunch:
            PausedDashboardContent(state: .lunch(store.secondsToLunchEnd ?? 0),
                                   emoji: store.settings.menuBarLunchEmoji)
        case .status(.offWork):
            PausedDashboardContent(state: .offWork(store.nextWorkdayText),
                                   emoji: store.settings.menuBarOffWorkEmoji)
        case .status(.restDay):
            restHero.frame(maxHeight: .infinity)
        case .status(.annualLeave):
            VStack(alignment: .leading, spacing: 14) {
                hero
                Text("带薪年假 · 已计入本期")
                    .font(Typo.label(11))
                    .foregroundStyle(Theme.accentText)
                statsRow
            }
        case .status(.beforeWork), .status(.working):
            VStack(alignment: .leading, spacing: 14) {
                hero
                progressSection
                statsRow
            }
        }
    }

    // MARK: 今日数字

    private var hero: some View {
        let amount = store.todayIncome(in: store.effectiveIncomeBasis, payroll: store.settings.payroll)
        let formattedAmount = Fmt.money(amount)
        let housing = store.todayHousingFundAccrued
        let rainbow = store.secondsToOffWork > 0 && store.secondsToOffWork <= 600
            && clock.dashboardVisible && !reduceMotion && !store.privacyMode
        let amountLabel = HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text("¥")
                .font(Typo.number(19, weight: .medium))
                .foregroundStyle(Theme.accentText)
            Text(formattedAmount)
                .font(Typo.number(46))
                .tracking(-0.8)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .contentTransition(reduceMotion ? .identity : .numericText(value: amount))
                .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: amount)
                .lineLimit(1)
                .minimumScaleFactor(housing == nil ? 0.6 : 0.42)
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("今日" + store.effectiveIncomeBasis.title)
                    .font(Typo.label(11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if store.status == .working {
                    Text("¥" + Fmt.perSecond(store.displayedIncome(store.perSecond)) + " / 秒")
                        .font(Typo.label(10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                Group {
                    if rainbow {
                        amountLabel
                            .hidden()
                            .overlay {
                                TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                                    ZStack {
                                        Color.white
                                        GradientFlow(phase: (timeline.date.timeIntervalSinceReferenceDate / 1.2)
                                            .truncatingRemainder(dividingBy: 1), spanScale: 1.5)
                                    }
                                }
                                .mask { amountLabel }
                                .accessibilityHidden(true)
                            }
                    } else {
                        amountLabel
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("¥" + formattedAmount)

                if let housing {
                    Spacer(minLength: 0)
                    housingFund(housing)
                }
            }
        }
    }

    private func housingFund(_ amount: Double) -> some View {
        let value = "+" + Fmt.currency(amount)
        return VStack(alignment: .trailing, spacing: 2) {
            Text("公积金")
                .font(Typo.label(10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(Typo.number(15))
                .foregroundStyle(Theme.accentText)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText(value: amount))
                .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: value)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.bottom, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("今日公积金增加 " + Fmt.currency(amount))
        .help(store.settings.payroll[.housing].employerPercent == nil
              ? "按已填写的个人缴存额和当日计薪进度估算。单位比例可在五险一金中补充。"
              : "按个人与单位缴存额合计，随当日计薪进度估算。")
    }

    // MARK: 进度

    private var progressSection: some View {
        let progress = store.todayProgress
        let showsFlow = progress > 0 && progress < 1 && clock.dashboardVisible && !reduceMotion && !store.privacyMode
        let rainbow = showsFlow && store.secondsToOffWork > 0 && store.secondsToOffWork <= 600
        return VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(progressTitle)
                    .font(Typo.label(11))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(Int((progress * 100).rounded()))%")
                    .font(Typo.number(15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.accentText)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .liquidGlassSurface(.clear, in: Capsule())
                    Capsule()
                        .fill(rainbow ? Color.white : Theme.accent)
                        .frame(width: geo.size.width * progress)
                        .overlay {
                            if showsFlow {
                                ProgressFlow(rainbow: rainbow)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: progress)
                }
            }
            .frame(height: 6)
        }
    }

    private var progressTitle: String {
        switch store.status {
        case .beforeWork: return "\(Fmt.clock(store.startMinutes)) 开工"
        case .offWork: return "已到下班时间 · 待打卡"
        default: return "距下班 " + Fmt.remaining(store.secondsToOffWork)
        }
    }

    // MARK: 三宫格

    private var statsRow: some View {
        HStack(spacing: 0) {
            statCell("时薪", "¥" + Fmt.money(store.displayedIncome(store.hourlyRate)))
            verticalDivider
            statCell("本期", "¥" + Fmt.money(store.displayedPayCycleEarned, decimals: 0))
            verticalDivider
            statCell("距发薪", store.paydayText)
        }
        .padding(.vertical, 4)
    }

    private var verticalDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 22)
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(Typo.tiny(10)).foregroundStyle(.secondary)
            statValue(value, size: 13)
        }
        .frame(maxWidth: .infinity)
    }

    private func statValue(_ value: String, size: CGFloat) -> some View {
        Text(value)
            .font(Typo.number(size, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    // MARK: 休息日

    private var restHero: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("🌿").font(.system(size: 26))
                Text("今天不用上班")
                    .font(Typo.number(21))
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 14) {
                miniStat("本期" + store.effectiveIncomeBasis.title, "¥" + Fmt.money(store.displayedPayCycleEarned, decimals: 0))
                miniStat("本月出勤", "\(store.workdaysThisMonth) 天")
                miniStat("距发薪", store.paydayText)
            }
            .padding(.top, 4)

            HStack(spacing: 5) {
                Image(systemName: "sunrise").font(.system(size: 9, weight: .medium))
                Text("下次开工 · " + store.nextWorkdayText)
            }
            .font(Typo.tiny(9.5))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassSurface(.regular,
                            in: RoundedRectangle(cornerRadius: Theme.popoverCornerRadius, style: .continuous),
                            fallbackStroke: Color.primary.opacity(0.12))
    }

    private func miniStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(Typo.tiny(9)).foregroundStyle(.secondary)
            statValue(value, size: 12.5)
        }
    }
}

private struct ModelCredit: View {
    let animates: Bool

    var body: some View {
        let modelName = Text(verbatim: "GPT-6 Luna").font(Typo.tiny(8))
        HStack(spacing: 3) {
            Text(verbatim: "Power by")
                .font(Typo.tiny(8))
                .foregroundStyle(Color.primary.opacity(0.26))
            modelName
                .foregroundStyle(.clear)
                .overlay {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animates)) { timeline in
                        let phase = animates
                            ? (timeline.date.timeIntervalSinceReferenceDate / 6).truncatingRemainder(dividingBy: 1)
                            : 0
                        GradientFlow(phase: phase)
                    }
                    .mask { modelName }
                    .accessibilityHidden(true)
                }
        }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private struct ProgressFlow: View {
    var rainbow = false

    var body: some View {
        TimelineView(.animation(minimumInterval: rainbow ? 1.0 / 60 : 1.0 / 30)) { timeline in
            GeometryReader { geometry in
                let width = geometry.size.width
                let period = rainbow ? 1.2 : 2.8
                let phase = (timeline.date.timeIntervalSinceReferenceDate / period).truncatingRemainder(dividingBy: 1)
                if rainbow {
                    GradientFlow(phase: phase, spanScale: 1.5)
                        .blur(radius: 2)
                } else {
                    let highlight = min(width * 0.65, 96)
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .cyan.opacity(0.18), location: 0.30),
                        .init(color: .white.opacity(0.42), location: 0.63),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                    .frame(width: highlight, height: geometry.size.height)
                    .offset(x: (width + highlight) * phase - highlight)
                }
            }
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PausedDashboardContent: View {
    enum State {
        case lunch(Double)
        case offWork(String)
    }

    let state: State
    let emoji: String

    private var isLunch: Bool {
        if case .lunch = state { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 7) {
            illustration

            VStack(spacing: 4) {
                Text(isLunch ? "午休充电中" : "下班啦！")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text(isLunch ? "小憩一会儿，下午再出发。" : "辛苦啦，接下来的时间归你。")
                    .font(Typo.label(11))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            detail
                .padding(.vertical, 5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var illustration: some View {
        let size: CGFloat = 54
        let color = Color(nsColor: isLunch ? .systemCyan : .systemIndigo)
        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.24), color.opacity(0.06), .clear],
                                     center: .center, startRadius: 3, endRadius: size * 0.65))
                .frame(width: size + 32, height: size + 32)
            Circle()
                .trim(from: 0.06, to: 0.43)
                .stroke(color.opacity(0.38), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                .frame(width: size + 6, height: size + 6)
                .rotationEffect(.degrees(13))
            Circle()
                .trim(from: 0.51, to: 0.87)
                .stroke(color.opacity(0.30), style: StrokeStyle(lineWidth: 0.8, lineCap: .round, dash: [2, 4]))
                .frame(width: size + 6, height: size + 6)
                .rotationEffect(.degrees(13))
            Text(emoji)
                .font(.system(size: size * 0.64))
                .rotationEffect(.degrees(isLunch ? -7 : 6))
                .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
            Image(systemName: isLunch ? "zzz" : "sparkles")
                .font(.system(size: 11, weight: .medium))
                .opacity(0.8)
                .offset(x: size * 0.64, y: -size * 0.29)
            Image(systemName: "sparkle")
                .font(.system(size: 7, weight: .medium))
                .opacity(0.5)
                .offset(x: -size * 0.63, y: size * 0.16)
            Circle().fill(color.opacity(0.56))
                .frame(width: 3, height: 3)
                .offset(x: size * 0.45, y: size * 0.38)
        }
        .foregroundStyle(Theme.accentText)
        .frame(height: size + 10)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var detail: some View {
        switch state {
        case .lunch(let remaining):
            timeLine("午休还剩", value: Fmt.remaining(remaining), symbol: "clock")
        case .offWork(let nextShift):
            timeLine("下次开工", value: nextShift, symbol: "sunrise")
        }
    }

    private func timeLine(_ label: String, value: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accentText)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
            Text(value)
                .font(Typo.number(13))
                .monospacedDigit()
                .foregroundStyle(Theme.accentText)
        }
        .font(Typo.label(11))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .liquidGlassSurface(.regular, tint: Theme.accent.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

struct PrivacyStamp: View {
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var strike = false
    private let ink = Color(nsColor: .adaptive(light: NSColor(hex: 0xAA3028),
                                               dark: NSColor(hex: 0xFF9388)))

    private struct Pose {
        var scale = 1.5
        var lift = -13.0
        var shake = 0.0
        var tilt = 5.0
        var opacity = 0.0
    }

    var body: some View {
        if !animated || reduceMotion {
            face
        } else {
            face.keyframeAnimator(initialValue: Pose(), trigger: strike) { face, pose in
                face.scaleEffect(pose.scale)
                    .rotationEffect(.degrees(pose.tilt))
                    .offset(x: pose.shake, y: pose.lift)
                    .opacity(pose.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0.91, duration: 0.10)
                    CubicKeyframe(1.04, duration: 0.065)
                    CubicKeyframe(1, duration: 0.125)
                }
                KeyframeTrack(\.lift) {
                    LinearKeyframe(2, duration: 0.10)
                    CubicKeyframe(0, duration: 0.08)
                }
                KeyframeTrack(\.shake) {
                    LinearKeyframe(0, duration: 0.10)
                    LinearKeyframe(-4, duration: 0.04)
                    LinearKeyframe(3, duration: 0.05)
                    LinearKeyframe(-1, duration: 0.05)
                    LinearKeyframe(0, duration: 0.05)
                }
                KeyframeTrack(\.tilt) {
                    LinearKeyframe(-3, duration: 0.10)
                    CubicKeyframe(2, duration: 0.06)
                    CubicKeyframe(0, duration: 0.13)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(1, duration: 0.055)
                }
            }
            .onAppear { DispatchQueue.main.async { strike = true } }
        }
    }

    private var face: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 19, weight: .bold))
                    .accessibilityHidden(true)
                Text("不许看")
                    .font(.system(size: 28, weight: .black))
            }
            Text("牛马机密")
                .font(.system(size: 9, weight: .bold))
                .tracking(3)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        // macOS 26+ 的 .glassEffect（SwiftUI.SDFLayer）在 rotationEffect 下会错算内容偏移并撑大背景，印章改用纯底色。
        .background(ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(ink, lineWidth: 2)
            RoundedRectangle(cornerRadius: 2).strokeBorder(ink.opacity(0.55), lineWidth: 1).padding(4)
        }
        .rotationEffect(.degrees(-8))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .allowsHitTesting(false)
    }
}

// MARK: - 计时卡片

struct MoyuCard: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var clock: TickClock
    @EnvironmentObject private var actions: RootActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var revealMotion: MoyuRevealMotion?
    @FocusState private var minutesFocused: Bool
    @Namespace private var presetGlassNamespace
    @State private var minutes = "5"
    @State private var addedMinutes: Int?
    @State private var issue: PunchIssue?
    let now: Date
    let seconds: Double
    let amount: Double?

    var body: some View {
        let day = store.punchLedger.calendar.startOfDay(for: now)
        return WorkTimerCard(title: "带薪摸🐟", durationLabel: "已休息", amountLabel: "摸鱼金额",
                             seconds: seconds, amount: amount, isRunning: store.moyuRunning,
                             canUseTimer: store.canToggleMoyu, toggle: { store.toggleMoyu() },
                             disclosure: .init(expanded: expanded, toggle: toggleExpanded)) {
            if !store.privacyMode {
                TimerBackgroundFlow(isRunning: store.moyuRunning,
                                    animates: clock.dashboardVisible && !reduceMotion)
            }
        } details: {
            disclosureContent(for: day)
        }
        .onChange(of: clock.dashboardVisible) { _, visible in
            if !visible { resetDisclosure() }
        }
        .onChange(of: store.privacyMode) { _, isPrivate in
            if isPrivate { resetDisclosure() }
        }
        .onChange(of: day) { _, _ in resetDisclosure() }
    }

    private var enteredMinutes: Int? {
        Int(minutes.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func toggleExpanded() {
        let start = Date()
        let initial = revealMotion.map { disclosureFraction(for: $0, at: start) } ?? (expanded ? 1 : 0)
        if !expanded {
            let limit = store.manualMoyuMinuteLimit(at: now)
            minutes = String(min(5, max(1, limit)))
            addedMinutes = nil
            issue = nil
        } else {
            minutesFocused = false
        }
        expanded.toggle()
        revealMotion = reduceMotion ? nil : MoyuRevealMotion(start: start, initial: initial, target: expanded ? 1 : 0)
    }

    private func resetDisclosure() {
        expanded = false
        revealMotion = nil
        minutesFocused = false
    }

    private func disclosureContent(for day: Date) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: revealMotion == nil)) { timeline in
            let fraction = revealMotion.map { disclosureFraction(for: $0, at: timeline.date) } ?? (expanded ? 1 : 0)
            let interactive = expanded && revealMotion == nil
            VStack(spacing: 0) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.accentText)
                    .rotationEffect(.degrees(180 * fraction))
                    .offset(y: -2.5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 11)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleExpanded)
                    .help(disclosure.label)
                    .overlay(alignment: .bottom) {
                        Divider()
                            .padding(.horizontal, 11)
                            .opacity(fraction)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)

                if expanded || revealMotion != nil {
                    MoyuRevealLayout(fraction: fraction) {
                        manualEntry(for: day)
                            .anchorPreference(key: MoyuRevealGeometry.self, value: .bounds) {
                                MoyuRevealGeometry(fullBounds: $0)
                            }
                    }
                    .transformAnchorPreference(key: MoyuRevealGeometry.self, value: .bounds) { geometry, bounds in
                        geometry.visibleBounds = bounds
                        geometry.expanded = expanded
                        geometry.animated = revealMotion != nil
                    }
                    .clipped()
                    .allowsHitTesting(interactive)
                    .disabled(!interactive)
                    .accessibilityHidden(!interactive)
                }
            }
            .onChange(of: timeline.date) { _, date in
                if let revealMotion, abs(disclosureFraction(for: revealMotion, at: date) - revealMotion.target) < 0.001 {
                    self.revealMotion = nil
                }
            }
        }
    }

    private func disclosureFraction(for motion: MoyuRevealMotion, at date: Date) -> Double {
        if let nativeFraction = actions.dashboardDisclosureFraction { return nativeFraction() ?? motion.initial }
        return motion.fraction(at: date)
    }

    private var disclosure: TimerCardDisclosure { .init(expanded: expanded, toggle: toggleExpanded) }

    private func manualEntry(for day: Date) -> some View {
        let limit = store.manualMoyuMinuteLimit(at: now)
        let valid = enteredMinutes.map { $0 > 0 && $0 <= limit } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("补记摸鱼时间").font(Typo.strong(12))
                Spacer(minLength: 0)
                if limit == 0 && (seconds >= 60 || addedMinutes != nil) {
                    Label("已达补记上限", systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.referenceCost)
                        .help("当前剩余可补记时长不足 1 分钟。")
                } else if let addedMinutes {
                    Label("已补记 \(addedMinutes) 分钟", systemImage: "checkmark")
                        .foregroundStyle(Theme.referenceCredit)
                } else {
                    Text(limit > 0 ? "最多 \(limit) 分钟" : "暂无可补记的工时")
                        .foregroundStyle(.secondary)
                }
            }
            .font(Typo.label(11))
            .lineLimit(1)

            GlassGroup(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach([5, 10], id: \.self) { preset in
                        let selected = enteredMinutes == preset
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                minutes = String(preset)
                                addedMinutes = nil
                                issue = nil
                            }
                        } label: {
                            Text("\(preset) 分钟")
                                .font(Typo.label(11))
                                .foregroundStyle(selected ? Theme.accentText : Color.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .liquidGlassPill(selected: selected,
                                                 selectedOpacity: 0.28,
                                                 fallbackSelectedFill: Theme.accentBg,
                                                 fallbackUnselectedFill: Color.primary.opacity(0.05))
                        }
                        .buttonStyle(.plain)
                        .liquidGlassID(preset, in: presetGlassNamespace)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .disabled(preset > limit)
                        .opacity(preset > limit ? 0.45 : 1)
                    }
                    HStack(spacing: 4) {
                        TextField("分钟", text: $minutes)
                            .textFieldStyle(.plain)
                            .font(Typo.number(13, weight: .medium))
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("自定义分钟数")
                            .frame(width: 34)
                            .focused($minutesFocused)
                            .disabled(limit == 0)
                            .onChange(of: minutes) { _, _ in
                                addedMinutes = nil
                                issue = nil
                            }
                            .onSubmit { if valid { confirmMinutes(on: day) } }
                        Text("分").font(Typo.label(11)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .liquidGlassSurface(.clear,
                                        tint: minutesFocused ? Theme.accent.opacity(0.10) : nil,
                                        in: Capsule(),
                                        fallbackFill: Color.primary.opacity(0.05),
                                        fallbackStroke: minutesFocused ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.10))
                    .frame(maxWidth: .infinity)
                    Button {
                        confirmMinutes(on: day)
                    } label: {
                        Label("补记", systemImage: "plus")
                            .lineLimit(1)
                            .fixedSize()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PopoverActionButtonStyle(prominent: true, compact: true))
                    .disabled(!valid)
                }
            }

            if let issue {
                Text(issue.message)
                    .font(Typo.label(11))
                    .foregroundStyle(Theme.referenceCost)
                    .fixedSize(horizontal: false, vertical: true)
            } else if limit > 0 && !valid {
                Text("请输入 1 至 \(limit) 的整分钟数。")
                    .font(Typo.label(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func confirmMinutes(on day: Date) {
        guard let enteredMinutes else { return }
        actions.confirmMoyuAddition(enteredMinutes) {
            issue = store.addManualMoyu(minutes: enteredMinutes, for: day)
            addedMinutes = issue == nil ? enteredMinutes : nil
        }
    }
}

struct MoyuRevealMotion {
    static let duration: TimeInterval = 0.26
    let start: Date
    let initial: Double
    let target: Double

    func fraction(at date: Date) -> Double {
        let t = min(max(date.timeIntervalSince(start) / Self.duration, 0), 1)
        let eased = t * t * (3 - 2 * t)
        return initial + (target - initial) * eased
    }
}

private struct MoyuRevealLayout: Layout {
    let fraction: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let fullSize = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: fullSize.width, height: fullSize.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct MeetingTimerCard: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var clock: TickClock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let seconds: Double
    let amount: Double?

    var body: some View {
        let basis = store.effectiveIncomeBasis.title
        WorkTimerCard(title: "会议焚烧机", durationLabel: "今日无效会议时长", amountLabel: "今日\(basis)会议计价",
                      seconds: seconds, amount: amount,
                      amountColor: Theme.meetingCost, isRunning: store.meetingRunning,
                      canUseTimer: store.canToggleMeeting, toggle: { store.toggleMeeting() }) {
            if !store.privacyMode {
                TimerBackgroundFlow(isRunning: store.meetingRunning,
                                    animates: clock.dashboardVisible && !reduceMotion,
                                    gradient: GradientFlow.meetingRed)
            }
        } details: {
            EmptyView()
        }
        .help("今日无效会议计价 = 今日累计会议时长 × \(basis)时薪")
    }
}

private struct TimerCardDisclosure {
    let expanded: Bool
    let toggle: () -> Void

    var label: String { expanded ? "收起摸鱼卡片" : "展开摸鱼卡片" }
}

private struct WorkTimerCard<Decoration: View, Details: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let durationLabel: String
    let amountLabel: String
    let seconds: Double
    let amount: Double?
    var amountColor = Theme.accentText
    let isRunning: Bool
    let canUseTimer: Bool
    let toggle: () -> Void
    var disclosure: TimerCardDisclosure?
    @ViewBuilder let decoration: () -> Decoration
    @ViewBuilder let details: () -> Details

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.popoverCornerRadius, style: .continuous)
        let cardContent = VStack(spacing: 0) {
            HStack(spacing: 10) {
                header.overlay {
                    if let disclosure {
                        Button(action: disclosure.toggle) {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(disclosure.label)
                        .accessibilityLabel(disclosure.label)
                    }
                }
                timerButton
            }
            .padding(.horizontal, 11)
            .padding(.top, 9)
            .padding(.bottom, disclosure == nil ? 9 : 0)

            details()
        }

        if #available(macOS 26.0, *) {
            cardContent
                .glassEffect(.clear.tint(isRunning ? amountColor.opacity(0.10) : nil), in: shape)
                .background {
                    ZStack {
                        Theme.accent.opacity(0.03)
                        decoration()
                    }
                    .clipShape(shape)
                }
                .overlay {
                    if isRunning {
                        shape.strokeBorder(amountColor.opacity(0.38), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            cardContent
                .background {
                    ZStack {
                        Theme.accent.opacity(0.04)
                        decoration()
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(isRunning ? Theme.accent.opacity(0.5) : Color.primary.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(Typo.strong(15))
                .foregroundStyle(.primary)
                .fixedSize()
                .frame(width: 75, alignment: .leading)
            metrics
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var timerButton: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: isRunning ? "stop.fill" : "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 8)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(isRunning ? "结束" : "开始")
            }
        }
        .accessibilityLabel("\(isRunning ? "结束" : "开始")\(title)计时")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isRunning)
        .buttonStyle(PopoverActionButtonStyle(prominent: !isRunning, compact: true))
        .disabled(!canUseTimer)
        .opacity(canUseTimer ? 1 : 0.45)
        .fixedSize()
    }

    private var metrics: some View {
        let duration = Fmt.hms(seconds)
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(duration)
                .font(Typo.number(12))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("\(durationLabel) \(duration)")
            if let amount {
                let formattedAmount = Fmt.currency(amount)
                Text("·")
                    .font(Typo.tiny())
                    .foregroundStyle(Color.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
                Text(formattedAmount)
                    .font(Typo.number(16, weight: .bold))
                    .foregroundStyle(amountColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: amount))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: formattedAmount)
                    .accessibilityLabel("\(amountLabel) \(formattedAmount)")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .foregroundStyle(Theme.accentText)
        .accessibilityElement(children: .combine)
    }
}

private struct TimerBackgroundFlow: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var motion = Motion()
    let isRunning: Bool
    let animates: Bool
    var gradient = GradientFlow.rainbow

    private static let idleSpeed = 1.0 / 8
    private static let runningSpeed = 1.0 / 2.4
    private static let transitionDuration: TimeInterval = 0.42

    private struct Motion {
        var start = Date()
        var phase = 0.0
        var initialSpeed = TimerBackgroundFlow.idleSpeed
        var targetSpeed = TimerBackgroundFlow.idleSpeed

        func sample(at date: Date) -> (phase: Double, speed: Double) {
            let elapsed = max(0, date.timeIntervalSince(start))
            let ramp = TimerBackgroundFlow.transitionDuration
            let rampElapsed = min(elapsed, ramp)
            let speed = initialSpeed + (targetSpeed - initialSpeed) * (rampElapsed / ramp)
            let distance = (initialSpeed + speed) / 2 * rampElapsed + targetSpeed * max(0, elapsed - ramp)
            return ((phase + distance).truncatingRemainder(dividingBy: 1), speed)
        }
    }

    var body: some View {
        let idleOpacity = colorScheme == .dark ? 0.065 : 0.055
        let runningOpacity = colorScheme == .dark ? 0.25 : 0.27
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animates)) { timeline in
            GradientFlow(phase: animates ? motion.sample(at: timeline.date).phase : 0.25, gradient: gradient)
        }
        .opacity(isRunning ? runningOpacity : idleOpacity)
        .animation(animates ? .easeInOut(duration: Self.transitionDuration) : nil, value: isRunning)
        .onChange(of: isRunning, initial: true) { _, running in
            let now = Date()
            let current = motion.sample(at: now)
            motion = Motion(start: now, phase: current.phase, initialSpeed: current.speed,
                            targetSpeed: running ? Self.runningSpeed : Self.idleSpeed)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GradientFlow: View {
    let phase: Double
    var spanScale: CGFloat = 1
    var gradient = Self.rainbow

    static let rainbow = Gradient(stops: [
        .init(color: Color(nsColor: .systemPink).opacity(0.82), location: 0),
        .init(color: Color(nsColor: .systemOrange), location: 0.14),
        .init(color: Color(nsColor: .systemYellow).opacity(0.7), location: 0.28),
        .init(color: Color(nsColor: .systemMint).opacity(0.85), location: 0.43),
        .init(color: Color(nsColor: .systemCyan), location: 0.56),
        .init(color: Color(nsColor: .systemIndigo).opacity(0.78), location: 0.72),
        .init(color: Color(nsColor: .systemPurple).opacity(0.9), location: 0.86),
        .init(color: Color(nsColor: .systemPink).opacity(0.82), location: 1)
    ])

    static let meetingRed: Gradient = {
        let red = Color(nsColor: .systemRed)
        return Gradient(stops: [
            .init(color: red.opacity(0.14), location: 0),
            .init(color: red.opacity(0.42), location: 0.19),
            .init(color: red.opacity(0.86), location: 0.41),
            .init(color: red.opacity(0.64), location: 0.61),
            .init(color: red.opacity(0.24), location: 0.85),
            .init(color: red.opacity(0.14), location: 1)
        ])
    }()

    var body: some View {
        Canvas { context, size in
            guard size.width > 0 else { return }
            let span = size.width * 0.96 * spanScale
            let tilt = size.height * 0.75
            // 沿水平方向移动一整个斜向渐变周期，接缝两侧颜色相同。
            let offset = (span + tilt * tilt / span) * phase
            let shading = GraphicsContext.Shading.linearGradient(
                gradient,
                startPoint: CGPoint(x: offset, y: 0),
                endPoint: CGPoint(x: offset + span, y: tilt),
                options: .repeat
            )
            context.fill(Path(CGRect(origin: .zero, size: size)), with: shading)
        }
    }
}
