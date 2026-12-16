import AppKit
import ServiceManagement
import SwiftUI

enum LoginItem {
    static var isRegistered: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            NSLog("开机自启设置失败: \(error.localizedDescription)")
            return false
        }
    }
}

final class SettingsSession: ObservableObject {
    @Published fileprivate var page: SettingsPage = .income
    @Published var draft: SettingsDraft {
        didSet { feedback = nil }
    }
    @Published private(set) var feedback: Feedback?
    private var baseline: SettingsDraft
    let store: AppStore
    private let loginStatus: () -> Bool
    private let setLogin: (Bool) -> Bool
    private let didApply: () -> Void

    enum Feedback {
        case applied, loginFailed
    }

    init(store: AppStore, loginStatus: @escaping () -> Bool = { LoginItem.isRegistered },
         setLogin: @escaping (Bool) -> Bool = LoginItem.set, didApply: @escaping () -> Void) {
        self.store = store
        self.loginStatus = loginStatus
        self.setLogin = setLogin
        self.didApply = didApply
        var current = store.settings
        current.launchAtLogin = loginStatus()
        let draft = SettingsDraft(current)
        self.draft = draft
        baseline = draft
    }

    var hasChanges: Bool { draft != baseline }

    var displayIncomeBasis: IncomeBasis {
        get { draft.payroll.values.enabled ? draft.incomeBasis ?? store.incomeBasis : .gross }
        set { draft.incomeBasis = newValue == store.incomeBasis ? nil : newValue }
    }

    var issue: AppSettings.Issue? {
        if case .failure(let issue) = draft.resolved() { return issue }
        return nil
    }

    func revert() {
        draft = baseline
    }

    func showPunchLedger() { page = .punchLedger }

    @discardableResult
    func apply() -> Bool {
        guard hasChanges else { return true }
        guard case .success(var candidate) = draft.resolved() else { return false }
        let systemLogin = loginStatus()
        if candidate.launchAtLogin == baseline.values.launchAtLogin {
            candidate.launchAtLogin = systemLogin
        } else if candidate.launchAtLogin != systemLogin && !setLogin(candidate.launchAtLogin) {
            feedback = .loginFailed
            return false
        }

        guard store.applySettings(candidate) == nil else { return false }
        if let basis = draft.incomeBasis { store.selectIncomeBasis(basis) }
        baseline = SettingsDraft(store.settings)
        draft = baseline
        feedback = .applied
        didApply()
        return true
    }

    func resetIncome() {
        store.resetAll()
        var current = store.settings
        current.launchAtLogin = loginStatus()
        baseline = SettingsDraft(current)
        draft = baseline
        didApply()
    }
}

fileprivate enum SettingsPage: String, CaseIterable, Identifiable {
    case income = "薪资"
    case punchLedger = "打卡账本"
    case schedule = "作息"
    case display = "菜单栏"
    case reminders = "提醒"
    case privacy = "隐私"
    case general = "通用"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .income: return "banknote"
        case .punchLedger: return "clock.badge.checkmark"
        case .schedule: return "calendar"
        case .display: return "menubar.rectangle"
        case .reminders: return "bell"
        case .privacy: return "lock.shield"
        case .general: return "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .income: return "设置月薪、发薪日及五险一金与个税测算"
        case .punchLedger: return "查看等效工资、实际工时和往期结算"
        case .schedule: return "配置每日工作班次、午休与出勤日历"
        case .display: return "自定义菜单栏显示内容与状态图标"
        case .reminders: return "管理上下班打卡提醒、收入礼炮与定时加油"
        case .privacy: return "保护顶栏金额与弹窗内容不被旁人看到"
        case .general: return "管理个人资料、软件更新与应用偏好"
        }
    }

    init(issue: AppSettings.Issue) {
        switch issue {
        case .nickname: self = .general
        case .salary, .payday, .payroll: self = .income
        case .schedule, .lunch, .weekdays: self = .schedule
        case .celebration, .encouragement: self = .reminders
        case .emoji: self = .display
        }
    }
}

/// 仿 iPhone Duo 悬浮竖向液态玻璃胶囊 Tab 栏：支持点击与按住拖动液态玻璃滑块实时折射切换
struct SettingsFloatingTabRail: View {
    static let railWidth: CGFloat = 54
    static let leadingInset: CGFloat = 14
    static let reservedContentLeading: CGFloat = 72
    private static let itemSize: CGFloat = 42
    private static let itemSpacing: CGFloat = 4
    private static let railPadding: CGFloat = 6
    private static let stride: CGFloat = itemSize + itemSpacing
    private static let coordinateSpaceName = "SettingsFloatingTabRail"

    @ObservedObject var session: SettingsSession
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredPage: SettingsPage?
    @State private var hoveringProfile = false
    @State private var isDragging = false
    @State private var isPressingActiveThumb = false
    @State private var dragCenterY: CGFloat?
    @State private var dragVelocityY: CGFloat = 0
    @State private var lastDragSample: (y: CGFloat, time: Date)?
    @State private var railPullY: CGFloat = 0

    private var pages: [SettingsPage] { SettingsPage.allCases }

    private var activeIndex: Int {
        pages.firstIndex(of: session.page) ?? 0
    }

    private var minCenterY: CGFloat { Self.railPadding + Self.itemSize / 2 }
    private var maxCenterY: CGFloat { minCenterY + CGFloat(max(0, pages.count - 1)) * Self.stride }
    private var railHeight: CGFloat {
        Self.railPadding * 2 + CGFloat(pages.count) * Self.itemSize + CGFloat(max(0, pages.count - 1)) * Self.itemSpacing
    }

    private var thumbCenterY: CGFloat {
        dragCenterY ?? centerY(for: activeIndex)
    }

    private var isThumbLifted: Bool {
        isDragging || isPressingActiveThumb
    }

    private var issuePage: SettingsPage? {
        if session.feedback == .loginFailed { return .general }
        if session.hasChanges, let issue = session.issue { return SettingsPage(issue: issue) }
        return nil
    }

    var body: some View {
        let shadowColor = Color.black.opacity(colorScheme == .dark ? 0.40 : 0.14)
        let activeLabelPage: SettingsPage? = isThumbLifted ? session.page : hoveredPage
        let activeLabelY: CGFloat? = {
            if isThumbLifted { return thumbCenterY }
            if let hoveredPage, let index = pages.firstIndex(of: hoveredPage) { return centerY(for: index) }
            return nil
        }()

        VStack(spacing: 0) {
            Spacer(minLength: 10)

            VStack(spacing: 14) {
                ZStack(alignment: .top) {
                    // 第一层：液态玻璃轨道 + 位于图标下方的锐利静止滑块 + 7 个清晰图标
                    GlassGroup(spacing: 6) {
                        ZStack(alignment: .top) {
                            restingThumb
                                .opacity(isThumbLifted ? 0 : 1)
                                .allowsHitTesting(false)

                            VStack(spacing: Self.itemSpacing) {
                                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                                    tabIconCell(page: page, index: index)
                                }
                            }
                            .padding(Self.railPadding)
                        }
                        .frame(width: Self.railWidth, height: railHeight)
                        .liquidGlassCard(.regular, interactive: true, in: Capsule()) {
                            Capsule()
                                .fill(.regularMaterial)
                                .overlay {
                                    Capsule()
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                }
                        }
                        .shadow(color: shadowColor, radius: 16, y: 6)
                    }

                    // 第二层：仅在按下/拖动时浮起的纯透无着色 .clear 液态玻璃放大镜液滴，
                    // 静止时不遮挡图标，拖动时纯净折射下方图标且无蓝雾/弧瓣伪影
                    if isThumbLifted {
                        draggingGlassLens(shadowColor: shadowColor)
                            .allowsHitTesting(false)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.86)))
                    }
                }
                .frame(width: Self.railWidth, height: railHeight)
                .offset(y: reduceMotion ? 0 : railPullY)
                .scaleEffect(x: 1, y: reduceMotion ? 1 : (1 + min(abs(railPullY) / 260, 0.025)),
                             anchor: railPullY >= 0 ? .top : .bottom)
                .contentShape(Capsule())
                .coordinateSpace(name: Self.coordinateSpaceName)
                .gesture(railDragGesture)
                .overlay(alignment: .topLeading) {
                    if let activeLabelPage, let activeLabelY {
                        Color.clear
                            .frame(width: 1, height: Self.itemSize)
                            .overlay(alignment: .leading) {
                                hoverPill(activeLabelPage.rawValue, emphasized: isThumbLifted)
                            }
                            .offset(x: Self.railWidth + (isThumbLifted ? 14 : 10),
                                    y: activeLabelY - Self.itemSize / 2)
                            .allowsHitTesting(false)
                    }
                }

                profileOrb(shadowColor: shadowColor)
            }

            Spacer(minLength: 14)
        }
        .padding(.leading, Self.leadingInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("设置分类")
    }

    private func centerY(for index: Int) -> CGFloat {
        minCenterY + CGFloat(index) * Self.stride
    }

    private func nearestIndex(for y: CGFloat) -> Int {
        let raw = Int(((y - minCenterY) / Self.stride).rounded())
        return min(max(raw, 0), max(0, pages.count - 1))
    }

    private func rubberBandedY(_ rawY: CGFloat) -> (thumbY: CGFloat, pullY: CGFloat) {
        if rawY < minCenterY {
            let overflow = minCenterY - rawY
            let damped = 14 * (1 - exp(-overflow / 38))
            return (minCenterY - damped * 0.55, -damped * 0.35)
        }
        if rawY > maxCenterY {
            let overflow = rawY - maxCenterY
            let damped = 14 * (1 - exp(-overflow / 38))
            return (maxCenterY + damped * 0.55, damped * 0.35)
        }
        return (rawY, 0)
    }

    private var railDragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                let startIndex = nearestIndex(for: value.startLocation.y)
                let moved = abs(value.translation.height) > 3

                if !isDragging && !isPressingActiveThumb && startIndex == activeIndex {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72)) {
                        isPressingActiveThumb = true
                    }
                }

                guard moved || isDragging || isPressingActiveThumb else { return }

                let now = Date()
                if let sample = lastDragSample {
                    let dt = max(now.timeIntervalSince(sample.time), 1.0 / 240.0)
                    let instant = (value.location.y - sample.y) / CGFloat(dt)
                    dragVelocityY = dragVelocityY * 0.55 + instant * 0.45
                }
                lastDragSample = (value.location.y, now)

                let banded = rubberBandedY(value.location.y)
                let targetIndex = nearestIndex(for: value.location.y)

                if moved && !isDragging {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72)) {
                        isDragging = true
                    }
                }

                if isDragging || moved {
                    dragCenterY = banded.thumbY
                    railPullY = banded.pullY
                    selectPageIfNeeded(at: targetIndex, animated: false)
                }
            }
            .onEnded { value in
                let moved = abs(value.translation.height) > 3
                let finalY: CGFloat
                if moved {
                    let projected = value.location.y + (value.predictedEndLocation.y - value.location.y) * 0.22
                    finalY = projected
                } else {
                    finalY = value.location.y
                }
                let targetIndex = nearestIndex(for: finalY)
                lastDragSample = nil

                withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.70)) {
                    selectPageIfNeeded(at: targetIndex, animated: false)
                    isDragging = false
                    isPressingActiveThumb = false
                    dragCenterY = nil
                    dragVelocityY = 0
                    railPullY = 0
                }
            }
    }

    private func selectPageIfNeeded(at index: Int, animated: Bool) {
        guard pages.indices.contains(index) else { return }
        let target = pages[index]
        guard session.page != target else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                session.page = target
            }
        } else {
            session.page = target
        }
    }

    private func tabIconCell(page: SettingsPage, index: Int) -> some View {
        let selected = session.page == page
        let hovered = hoveredPage == page && !isDragging
        let hasIssue = issuePage == page
        let distance = abs(thumbCenterY - centerY(for: index))
        let proximity = max(0, 1 - distance / Self.stride)

        return ZStack {
            if hovered && !selected {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
            }

            Image(systemName: page.symbol)
                .font(.system(size: 17, weight: proximity > 0.5 ? .semibold : .medium))
                .symbolVariant(proximity > 0.5 ? .fill : .none)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(proximity > 0.5 ? Theme.accent
                                 : (hovered ? Color.primary : Color.primary.opacity(colorScheme == .dark ? 0.72 : 0.60)))
                .scaleEffect(1 + 0.06 * proximity + (isThumbLifted ? 0.06 * proximity : 0))
        }
        .frame(width: Self.itemSize, height: Self.itemSize)
        .overlay(alignment: .topTrailing) {
            if hasIssue {
                Circle()
                    .fill(Color(nsColor: .systemRed))
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1)
                    }
                    .offset(x: -5, y: 5)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Circle())
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                if inside {
                    hoveredPage = page
                } else if hoveredPage == page {
                    hoveredPage = nil
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction {
            selectPageIfNeeded(at: index, animated: true)
        }
    }

    /// 静止状态位于图标下方的干净圆形高亮滑块（图标 100% 锐利无模糊）
    private var restingThumb: some View {
        Circle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.18) : Color.primary.opacity(0.085))
            .overlay {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(colorScheme == .dark ? 0.34 : 0.85),
                                .clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.07), radius: 3, y: 1)
            .frame(width: Self.itemSize, height: Self.itemSize)
            .offset(y: thumbCenterY - Self.itemSize / 2)
            .animation(reduceMotion || isDragging ? nil : .spring(response: 0.36, dampingFraction: 0.72), value: activeIndex)
    }

    /// 拖动状态浮在图标上方的纯透无着色 .clear 液态玻璃放大镜液滴
    private func draggingGlassLens(shadowColor: Color) -> some View {
        let speedStretch: CGFloat = isDragging && !reduceMotion
            ? min(abs(dragVelocityY) / 140, 12)
            : 0
        let thumbWidth = max(46, 54 - speedStretch * 0.28)
        let thumbHeight = 50 + speedStretch
        let lensShape = Capsule()

        return Group {
            if #available(macOS 26.0, *) {
                Color.clear
                    .frame(width: thumbWidth, height: thumbHeight)
                    .glassEffect(.clear.interactive(true), in: lensShape)
                    .overlay {
                        lensShape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(colorScheme == .dark ? 0.50 : 0.90),
                                        .white.opacity(colorScheme == .dark ? 0.14 : 0.25),
                                        .white.opacity(colorScheme == .dark ? 0.28 : 0.55)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                    }
                    .shadow(color: shadowColor, radius: 14, y: 6)
            } else {
                lensShape
                    .fill(Color.primary.opacity(0.09))
                    .overlay {
                        lensShape.strokeBorder(.white.opacity(0.6), lineWidth: 1)
                    }
                    .frame(width: thumbWidth, height: thumbHeight)
            }
        }
        .offset(y: thumbCenterY - thumbHeight / 2)
    }

    private func profileOrb(shadowColor: Color) -> some View {
        let current = session.store.settings.profile
        let isGeneral = session.page == .general

        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.72)) {
                session.page = .general
            }
        } label: {
            ProfileAvatar(data: current.avatarData, size: 38).equatable()
                .frame(width: 48, height: 48)
                .liquidGlassSurface(.regular,
                                    tint: isGeneral ? Theme.accent.opacity(0.24) : nil,
                                    interactive: true,
                                    in: Circle(),
                                    fallbackFill: Color(nsColor: .controlBackgroundColor),
                                    fallbackStroke: Color.primary.opacity(0.10))
                .shadow(color: shadowColor, radius: 16, y: 6)
                .scaleEffect(hoveringProfile && !reduceMotion ? 1.05 : 1.0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                hoveringProfile = inside
            }
        }
        .overlay(alignment: .leading) {
            if hoveringProfile {
                hoverPill(current.displayName, emphasized: false)
                    .offset(x: 60)
            }
        }
        .accessibilityLabel("\(current.displayName)，前往个人资料")
    }

    private func hoverPill(_ text: String, emphasized: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(emphasized ? Theme.accentText : .primary)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .liquidGlassSurface(.regular,
                                tint: emphasized ? Theme.accent.opacity(0.14) : nil,
                                in: Capsule(),
                                fallbackFill: Color(nsColor: .controlBackgroundColor),
                                fallbackStroke: Color.primary.opacity(0.10))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.12), radius: 12, y: 4)
            .allowsHitTesting(false)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
    }
}

struct SettingsView: View {
    @EnvironmentObject private var actions: RootActions
    @ObservedObject var session: SettingsSession
    @ObservedObject var store: AppStore
    @ObservedObject var softwareUpdater: SoftwareUpdater
    var closeAndShowSetup: () -> Void
    var openOnboarding: () -> Void
    var previewEncouragement: () -> Void
    var previewPunchReminder: (PunchReminder.Kind) -> Void
    var previewUpdatePrompt: () -> Void
    var chooseAvatar: ProfileAvatarPicker

    @State private var confirmReset = false
    @FocusState private var emojiFocused: EmojiField?

    private enum EmojiField: Hashable {
        case regular, lunch, offWork
    }

    var body: some View {
        let page = session.page
        ZStack(alignment: .leading) {
            GeometryReader { geometry in
                let contentWidth = min(max(0, geometry.size.width - 48), 640)

                if #available(macOS 26.0, *) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            pageContent(page)
                        }
                        .frame(width: contentWidth, alignment: .leading)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                        .frame(maxWidth: .infinity)
                    }
                    .id(page)
                    .liquidScrollEdge(.all)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        applyBar(floatingGlass: true)
                            .frame(width: contentWidth)
                            .padding(.top, 4)
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                pageContent(page)
                            }
                            .frame(width: contentWidth, alignment: .leading)
                            .padding(.top, 4)
                            .padding(.bottom, 20)
                            .frame(maxWidth: .infinity)
                        }
                        .id(page)

                        applyBar(floatingGlass: false)
                            .padding(.vertical, 13)
                            .frame(width: contentWidth)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.leading, SettingsFloatingTabRail.reservedContentLeading)

            SettingsFloatingTabRail(session: session)
                .zIndex(1)
        }
        .background { LiquidGlassWindowBackground(style: .regular, cornerRadius: 16).ignoresSafeArea() }
        .tint(Theme.accent)
        .liquidGlassButtonStyle()
        .textFieldStyle(.roundedBorder)
        .pickerStyle(.menu)
        .alert("重新设置月薪？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("清空并重新设置", role: .destructive) {
                session.resetIncome()
                closeAndShowSetup()
            }
        } message: {
            Text("清空月薪和今日休息记录，并放弃这次未应用的修改。")
        }
    }

    private func pageHeader(_ page: SettingsPage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(page.rawValue)
                .font(.system(size: 20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(page.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private func pageContent(_ page: SettingsPage) -> some View {
        switch page {
        case .income:
            pageHeader(.income)
            income
        case .punchLedger:
            PunchLedgerSettingsView()
                .environmentObject(store)
        case .schedule:
            pageHeader(.schedule)
            workHours
            attendance
            workdayCalendar
        case .display:
            pageHeader(.display)
            menuBarOptions
            menuBarIcons
            menuBarPreview
        case .reminders:
            pageHeader(.reminders)
            punchReminders
            timedEffects
        case .privacy:
            pageHeader(.privacy)
            privacy
        case .general:
            pageHeader(.general)
            general
        }
    }

    @ViewBuilder
    private var income: some View {
        let candidate = try? session.draft.resolved().get()
        let estimate = candidate.flatMap { store.payrollEstimate(for: $0) }
        let payrollEnabled = session.draft.payroll.values.enabled

        SettingsSection("工资基础") {
            SettingsRow("税前月薪", detail: "用于计算日薪、时薪和每秒进账。") {
                amountField("税前月薪", text: $session.draft.salary)
            }
            Divider()
            SettingsRow("发薪日", detail: "林子晋日是每月第 5 个工作日。账本在发薪日零点换期。") {
                HStack(spacing: 7) {
                    Text("每月").foregroundStyle(.secondary)
                    Picker("发薪日", selection: $session.draft.values.payday) {
                        ForEach(1...28, id: \.self) { Text("\($0) 号").tag($0) }
                        Divider()
                        Text("林子晋日").tag(AppSettings.linZijinPayday)
                    }
                    .labelsHidden()
                    .frame(width: 110, alignment: .trailing)
                }
            }
        }
        SettingsSection("扣缴与金额显示") {
            SettingsRow("五险一金与个税", detail: "启用后可测算到手收入。") {
                toggle("五险一金与个税", $session.draft.payroll.values.enabled)
            }
            Divider()
            SettingsRow("金额口径", detail: payrollEnabled
                        ? "用于菜单栏和收入详情，也可通过右键菜单切换。"
                        : "启用五险一金与个税后可选择到手。") {
                Picker("金额口径", selection: $session.displayIncomeBasis) {
                    ForEach(IncomeBasis.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 126, alignment: .trailing)
                .disabled(!payrollEnabled)
            }
        }
        VStack(alignment: .leading, spacing: 14) {
            incomePreview(candidate)
            if payrollEnabled {
                Divider()
                PayrollEstimateView(estimate: estimate, period: store.payrollPeriod)
            }
        }
        .padding(16)
        .liquidGlassSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                            fallbackFill: Color.primary.opacity(0.035))
        PayrollSettingsView(draft: $session.draft.payroll, estimate: estimate, period: store.payrollPeriod)
    }

    private func incomePreview(_ candidate: AppSettings?) -> some View {
        let days = candidate.map { store.workdaysThisMonth(for: $0) } ?? 0
        let day = candidate.map { days > 0 ? $0.monthlySalary / Double(days) : 0 } ?? 0
        let second = candidate.map { day / $0.dailyWorkSeconds } ?? 0

        return IncomePreviewSection(
            title: "税前计薪预览",
            detail: session.hasChanges ? "按未应用的设置" : "按当前设置",
            values: [
                ("本月出勤", candidate == nil ? "—" : "\(days) 天"),
                ("日薪", days > 0 ? "¥" + Fmt.money(day) : "—"),
                ("折合时薪", days > 0 ? "¥" + Fmt.money(second * 3600) : "—"),
                ("每秒进账", days > 0 ? "¥" + Fmt.perSecond(second) : "—")
            ]
        )
    }

    private var workHours: some View {
        SettingsSection("班次与午休") {
            SettingsRow("工作班次", detail: "24 小时制，例如 09:00。") {
                SettingsTimeRange(start: $session.draft.start, end: $session.draft.end, labels: ("上班时间", "下班时间"))
            }
            Divider()
            SettingsRow("扣除午休", detail: "午休时段暂停计薪。") {
                toggle("扣除午休", $session.draft.values.lunchEnabled)
            }
            if session.draft.values.lunchEnabled {
                Divider()
                SettingsRow("午休时段") {
                    SettingsTimeRange(start: $session.draft.lunchStart, end: $session.draft.lunchEnd,
                                      labels: ("午休开始", "午休结束"))
                }
            }
        }
    }

    private var attendance: some View {
        SettingsSection("每周出勤日") {
            SettingsWeekdayPicker(days: $session.draft.values.weekdays, distinguishesUnselectedDays: true)
                .padding(.vertical, 6)
        }
    }

    private var workdayCalendar: some View {
        SettingsSection("节假日与调休") {
            SettingsRow("同步中国大陆工作日", detail: "自动计入节假日和调休补班。") {
                toggle("同步中国大陆工作日", $session.draft.values.workdaySyncEnabled)
            }
            if session.draft.values.workdaySyncEnabled {
                HStack(spacing: 8) {
                    if store.isWorkdaySyncing && store.workdaySyncEnabled {
                        ProgressView().controlSize(.small).accessibilityLabel("正在同步")
                    }
                    Text(store.workdaySyncEnabled ? store.workdaySyncStatus : "应用修改后开始同步。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if store.workdaySyncEnabled {
                        Button("立即同步") { store.syncWorkdays() }
                            .disabled(store.isWorkdaySyncing)
                    }
                }
                .padding(.bottom, 10)
            }
        }
    }

    private var menuBarOptions: some View {
        SettingsSection("显示方式") {
            SettingsRow("显示内容") {
                Picker("顶栏显示内容", selection: $session.draft.values.menuBarMode) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 126, alignment: .trailing)
            }
        }
    }

    private var privacy: some View {
        SettingsSection("收入隐私") {
            SettingsRow("隐私模式", detail: "模糊弹窗内容和顶栏金额，切换后立即生效。") {
                toggle("隐私模式", Binding(
                    get: { store.privacyMode },
                    set: { if $0 != store.privacyMode { actions.togglePrivacy() } }
                ))
            }
            Divider()
            PrivacyPasswordRow(isSet: store.hasPrivacyPassword, action: actions.managePrivacyPassword)
        }
    }

    private var menuBarIcons: some View {
        SettingsSection("状态图标") {
            SettingsRow("显示图标") {
                toggle("显示图标", $session.draft.values.showEmoji)
                    .disabled(session.draft.values.menuBarMode == .iconOnly)
            }
            Divider()
            SettingsRow("常规图标", detail: "粘贴一个 Emoji，或从表情面板选择。") {
                emojiPicker("常规图标", text: $session.draft.emoji, field: .regular)
            }
            Divider()
            SettingsRow("午休图标") {
                emojiPicker("午休图标", text: $session.draft.lunchEmoji, field: .lunch)
            }
            Divider()
            SettingsRow("下班图标") {
                emojiPicker("下班图标", text: $session.draft.offWorkEmoji, field: .offWork)
            }
        }
    }

    private var menuBarPreview: some View {
        SettingsSection("菜单栏预览") {
            SettingsRow("显示预览", detail: "以当前数据展示所选样式。") {
                let payroll = session.draft.payroll.resolved() ?? store.settings.payroll
                SettingsMenuPreview(title: store.menuBarTitle(for: session.draft.menuBarAppearance,
                                                              incomeBasis: session.displayIncomeBasis, payroll: payroll),
                                    isPrivate: store.privacyMode)
            }
        }
    }

    private func emojiPicker(_ label: String, text: Binding<String>, field: EmojiField) -> some View {
        HStack(spacing: 8) {
            TextField(label, text: text)
                .accessibilityLabel(label)
                .multilineTextAlignment(.center)
                .focused($emojiFocused, equals: field)
                .frame(width: 50)
            Button("选择表情…") {
                emojiFocused = field
                DispatchQueue.main.async {
                    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                        editor.selectAll(nil)
                    }
                    NSApp.orderFrontCharacterPalette(nil)
                }
            }
            .accessibilityLabel("选择" + label)
        }
    }

    private var punchReminders: some View {
        SettingsSection("打卡提醒") {
            SettingsRow("上下班弹窗", detail: "出勤日到了上下班时间，在菜单栏图标下方持续提示，点击打卡或关闭后收起。") {
                toggle("上下班弹窗", $session.draft.values.punchReminderEnabled)
            }
            Divider()
            SettingsRow("弹窗预览") {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("上班提醒") { previewPunchReminder(.clockIn) }
                            .accessibilityLabel("预览上班提醒")
                        Button("下班提醒") { previewPunchReminder(.clockOut) }
                            .accessibilityLabel("预览下班提醒")
                    }
                }
            }
        }
    }

    private var timedEffects: some View {
        SettingsSection("提醒效果") {
            incomeCelebration
            Divider()
            workEncouragement
        }
    }

    @ViewBuilder
    private var incomeCelebration: some View {
        SettingsRow("收入礼炮", detail: "按当前金额口径，今日收入每跨过设定的整元档位就播放礼炮。") {
            toggle("收入礼炮", $session.draft.values.incomeCelebrationEnabled)
        }
        if session.draft.values.incomeCelebrationEnabled {
            Divider()
            SettingsRow("触发间隔", detail: "请输入整数元。") {
                amountField("礼炮触发间隔", text: $session.draft.celebrationStep)
            }
        }
    }

    @ViewBuilder
    private var workEncouragement: some View {
        SettingsRow("定时加油", detail: "按累计工作时间在顶栏播放，午休暂停。") {
            toggle("定时加油", $session.draft.values.workEncouragementEnabled)
        }
        if session.draft.values.workEncouragementEnabled {
            Divider()
            SettingsRow("加油间隔") {
                HStack(spacing: 8) {
                    TextField("加油间隔", text: $session.draft.encouragementMinutes)
                        .accessibilityLabel("加油间隔（分钟）")
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 64)
                    Text("分钟").foregroundStyle(.secondary)
                    Button("试播", action: previewEncouragement)
                    .accessibilityLabel("试播定时加油")
                    .disabled(session.draft.validEncouragementMinutes == nil)
                }
            }
        }
    }

    @ViewBuilder
    private var general: some View {
        SettingsSection("个人资料") {
            ProfileEditor(profile: $session.draft.values.profile, chooseAvatar: chooseAvatar)
        }
        softwareUpdates
        SettingsSection("启动与引导") {
            SettingsRow("开机自动启动", detail: LoginItem.requiresApproval
                        ? "请在系统设置的「登录项」中允许启动。"
                        : "登录 Mac 时自动显示菜单栏图标。") {
                toggle("开机自动启动", $session.draft.values.launchAtLogin)
            }
            Divider()
            SettingsRow("使用引导", detail: "查看欢迎窗，按步骤调整月薪和作息。") {
                Button("打开引导", action: openOnboarding)
            }
        }
        SettingsSection("应用与数据") {
            SettingsRow("重新设置月薪", detail: "清空月薪及今日休息记录。") {
                Button("重新设置…") { confirmReset = true }
            }
            Divider()
            SettingsRow("牛马鼓励器") {
                Button("退出应用") { NSApp.terminate(nil) }
            }
        }
    }

    private var softwareUpdates: some View {
        let version = SoftwareUpdater.displayVersion
        let lastCheck = softwareUpdater.lastCheck.map {
            "上次检查 \($0.formatted(date: .abbreviated, time: .shortened))"
        } ?? "尚未检查更新"

        return SettingsSection("软件更新") {
            SettingsRow("当前版本 \(version)", detail: lastCheck) {
                Button("检查更新…", action: softwareUpdater.check)
                    .disabled(!softwareUpdater.canCheck)
            }
            Divider()
            SettingsRow("自动检查更新", detail: "自动检查并接收新版本发布推送，更新偏好即时保存。") {
                toggle("自动检查更新", Binding(
                    get: { softwareUpdater.automaticallyChecks }, set: softwareUpdater.setAutomaticChecks
                ))
            }
            Divider()
            SettingsRow("自动下载并安装", detail: "新版本后台下载完成后弹出快捷重启提示，也可在退出时自动安装。") {
                toggle("自动下载并安装", Binding(
                    get: { softwareUpdater.automaticallyInstalls }, set: softwareUpdater.setAutomaticInstallation
                ))
                .disabled(!softwareUpdater.automaticallyChecks)
            }
            Divider()
            SettingsRow("更新提示预览", detail: "预览菜单栏下方的新版本快捷更新弹窗。") {
                Button("预览弹窗", action: previewUpdatePrompt)
            }
        }
    }

    private func applyBar(floatingGlass: Bool) -> some View {
        let hasError = session.feedback == .loginFailed || (session.hasChanges && session.issue != nil)
        let statusTint: Color? = hasError ? Color(nsColor: .systemRed).opacity(0.16)
            : (session.hasChanges ? Theme.accent.opacity(0.12) : nil)
        let statusView = Group {
            if session.feedback == .loginFailed {
                Button {
                    session.page = .general
                } label: {
                    Label("无法更改开机自启，请检查系统登录项。", systemImage: "exclamationmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(nsColor: .systemRed))
            } else if session.hasChanges, let issue = session.issue {
                Button {
                    session.page = SettingsPage(issue: issue)
                } label: {
                    Label(issue.message, systemImage: "exclamationmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(nsColor: .systemRed))
            } else if session.hasChanges {
                Label("有未应用的修改", systemImage: "circle.dotted")
                    .foregroundStyle(.secondary)
            } else {
                Label(session.feedback == .applied ? "修改已应用" : "设置已生效", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .fixedSize(horizontal: false, vertical: true)

        return GlassGroup(spacing: 12) {
            HStack(spacing: 10) {
                if floatingGlass {
                    statusView
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .liquidGlassSurface(.regular, tint: statusTint, interactive: hasError, in: Capsule())
                    Spacer(minLength: 8)
                } else {
                    statusView
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 8) {
                    Button("撤销修改") { session.revert() }
                        .liquidGlassButton()
                        .disabled(!session.hasChanges)
                    Button("应用修改") { session.apply() }
                        .liquidGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.hasChanges || session.issue != nil)
                }
                .controlSize(.large)
            }
        }
    }

    private func amountField(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: 5) {
            Text("¥").foregroundStyle(.secondary)
            TextField(label, text: text, prompt: Text("0"))
                .labelsHidden()
                .accessibilityLabel(label)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 112)
        }
        .accessibilityElement(children: .contain)
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IncomePreviewSection: View {
    let title: String
    let detail: String
    let values: [(title: String, value: String)]
    var total: (title: String, value: String)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 6) {
                ForEach(values.indices, id: \.self) { index in
                    metric(values[index])
                }
                if let total {
                    metric(total, isTotal: true)
                        .padding(.top, 4)
                }
            }
        }
    }

    private func metric(_ item: (title: String, value: String), isTotal: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(item.title)
                .font(.system(size: 12, weight: isTotal ? .semibold : .regular))
                .foregroundStyle(isTotal ? .primary : .secondary)
            Spacer()
            Text(item.value)
                .font(Typo.number(isTotal ? 20 : 14))
                .monospacedDigit()
                .foregroundStyle(isTotal ? Theme.accentText : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PrivacyPasswordRow: View {
    let isSet: Bool
    let action: () -> Void

    var body: some View {
        SettingsRow("隐私密码", detail: isSet ? "已设置 · 关闭时验证" : "启用隐私模式前需要设置。") {
            Button(isSet ? "更改密码…" : "设置密码…", action: action)
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
}

struct SettingsTimeRange: View {
    @Binding var start: String
    @Binding var end: String
    let labels: (String, String)

    var body: some View {
        HStack(spacing: 7) {
            TextField(labels.0, text: $start, prompt: Text("09:00"))
                .accessibilityLabel(labels.0)
            Text("至").foregroundStyle(.secondary)
            TextField(labels.1, text: $end, prompt: Text("18:00"))
                .accessibilityLabel(labels.1)
        }
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .frame(width: 158)
    }
}

struct SettingsWeekdayPicker: View {
    @Binding var days: Set<Int>
    var distinguishesUnselectedDays = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var weekdayGlassNamespace

    var body: some View {
        GlassGroup(spacing: 6) {
            HStack(spacing: 6) {
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { index in
                    if #available(macOS 26.0, *) {
                        glassDayButton(index)
                    } else if distinguishesUnselectedDays {
                        dayToggle(index).tint(days.contains(index) ? Theme.accent : .secondary)
                    } else {
                        dayToggle(index)
                    }
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private func glassDayButton(_ index: Int) -> some View {
        let day = AppStore.weekdaySymbols[index - 1]
        let selected = days.contains(index)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                if selected {
                    days.remove(index)
                } else {
                    days.insert(index)
                }
            }
        } label: {
            Text(day)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white : (distinguishesUnselectedDays ? Color.secondary : Color.primary))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .liquidGlassPill(selected: selected, tint: Theme.accent, prominentSelected: true)
        }
        .buttonStyle(.plain)
        .liquidGlassID(index, in: weekdayGlassNamespace)
        .accessibilityLabel("星期" + day)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func dayToggle(_ index: Int) -> some View {
        let day = AppStore.weekdaySymbols[index - 1]
        return Toggle(isOn: Binding(
            get: { days.contains(index) },
            set: { selected in
                if selected {
                    days.insert(index)
                } else {
                    days.remove(index)
                }
            }
        )) {
            Text(day).frame(maxWidth: .infinity)
        }
        .toggleStyle(.button)
        .accessibilityLabel("星期" + day)
    }
}

private struct SettingsMenuPreview: View {
    let title: String
    let isPrivate: Bool
    @StateObject private var model = MenuBarTitleModel()

    var body: some View {
        ZStack { MenuBarTitleView(model: model) }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .liquidGlassSurface(.regular, in: Capsule(), fallbackFill: Color.primary.opacity(0.07))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AppStore.privacySafeTitle(title, isPrivate: isPrivate))
            .onChange(of: title, initial: true) { _, value in model.title = value }
            .onChange(of: isPrivate, initial: true) { _, value in model.isPrivate = value }
    }
}
