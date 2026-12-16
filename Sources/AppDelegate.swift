import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {

    let store: AppStore
    let clock = TickClock()
    let actions = RootActions()
    private lazy var softwareUpdater = SoftwareUpdater()
    private lazy var dailyAdvice = DailyAdvice()

    private var statusItem: NSStatusItem?
    private var isTrackingContextMenu = false
    private var wantsSettingsAfterContextMenu = false
    private let menuBarTitleModel = MenuBarTitleModel()
    private var menuBarTitleWidth: NSLayoutConstraint?
    private var popover: NSPopover?
    private var dashboardResize: (height: CGFloat, inset: CGFloat, id: UUID)?
    private var dashboardReveal: (range: ClosedRange<CGFloat>, inset: CGFloat)?
    private var onboardingPopover: NSPopover?
    private var punchCalendarWindow: NSWindow?
    private var workExpenseWindow: NSWindow?
    private var popoverBehaviorBeforeExpense: NSPopover.Behavior?
    private var settingsWindow: NSWindow?
    private var settingsSession: SettingsSession?
    private var timer: Timer?
    private var appearanceObservation: NSKeyValueObservation?
    private var privacyObservation: AnyCancellable?
    private var moyuObservation: AnyCancellable?
    private var updatePromptObservation: AnyCancellable?
    private var showingModalPrompt = false
    private var incomeMilestones = IncomeMilestoneTracker()
    private let incomeConfetti = IncomeConfetti()
    private var encouragementTracker = WorkEncouragementTracker()
    private let encouragementEffect = EncouragementEffect()
    private let punchReminderPopup = PunchReminderPopup()
    private let updateReminderPopup = UpdateReminderPopup()
    private var shownPunchReminder: PunchReminder?

    init(store: AppStore = AppStore()) {
        self.store = store
        super.init()
    }

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment
        if env["NIUMA_DARK"] != nil {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            DispatchQueue.main.async {
                self?.popover?.appearance = app.effectiveAppearance
                self?.onboardingPopover?.appearance = app.effectiveAppearance
                self?.punchReminderPopup.updateAppearance(app.effectiveAppearance)
                self?.updateReminderPopup.updateAppearance(app.effectiveAppearance)
            }
        }

        setupStatusItem()
        privacyObservation = store.$privacyMode.removeDuplicates().sink { [weak self] isPrivate in
            self?.updateTitle(privacy: isPrivate)
            if isPrivate {
                self?.encouragementEffect.cancel()
                self?.dailyAdvice.cancel()
                self?.workExpenseWindow?.close()
            }
        }
        moyuObservation = store.$moyuRunning.removeDuplicates().sink { [weak self] running in
            self?.menuBarTitleModel.moyuRunning = running
            // @Published 在写入前通知，等当前赋值完成再读标题。
            DispatchQueue.main.async { [weak self] in self?.updateTitle() }
        }
        wireActions()
        startTimer()
        softwareUpdater.onBringPromptToFocus = { [weak self] in
            self?.presentUpdateReminder(forceFocus: true)
        }
        updatePromptObservation = softwareUpdater.$activePrompt.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.updateUpdateReminder() }
        }
        softwareUpdater.start()
        store.updateWorkdaysIfNeeded()
        updateIncomeCelebration()
        updateWorkEncouragement()
        dailyAdvice.update(store: store, at: store.now)

        if store.shouldShowWelcome || !store.isConfigured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showPopover()
            }
        }
        if env["NIUMA_SHOW_POPOVER"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.showPopover()
            }
        }
        if env["NIUMA_SHOW_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.showSettings()
            }
        }
        if env["NIUMA_PREVIEW_UPDATE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.softwareUpdater.previewPrompt()
            }
        }
        if let raw = env["NIUMA_QUIT_AFTER"], let seconds = Double(raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - 顶栏

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        softwareUpdater.stop()
        dailyAdvice.cancel()
        incomeConfetti.cancel()
        encouragementEffect.cancel()
        punchReminderPopup.dismiss(animated: false)
        updateReminderPopup.dismiss(animated: false)
        workExpenseWindow?.close()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let window = settingsWindow, let session = settingsSession, session.hasChanges else {
            return .terminateNow
        }
        guard window.attachedSheet == nil else { return .terminateCancel }
        resolveSettingsEdits(in: window, session: session) { sender.reply(toApplicationShouldTerminate: $0) }
        return .terminateLater
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .noImage
            button.toolTip = "牛马鼓励器"
            button.font = MenuBarTitleLayout.font
            button.title = ""
            let titleView = MenuBarHostingView(rootView: MenuBarTitleView(model: menuBarTitleModel))
            titleView.translatesAutoresizingMaskIntoConstraints = false
            titleView.clipsToBounds = true
            button.addSubview(titleView)
            let width = titleView.widthAnchor.constraint(equalToConstant: 1)
            NSLayoutConstraint.activate([
                titleView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                titleView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                titleView.heightAnchor.constraint(equalToConstant: 22),
                width
            ])
            menuBarTitleWidth = width
        }
        statusItem = item
        updateTitle()
    }

    private func updateTitle(privacy: Bool? = nil, playIntro: Bool = false) {
        guard let button = statusItem?.button else { return }
        let title = store.menuBarTitle
        let layout = MenuBarTitleLayout(title)
        let reservedWidth = store.menuBarSizingTitles.map { MenuBarTitleLayout($0).displayWidth }.max() ?? 0
        setMenuBarWidth(max(reservedWidth, layout.displayWidth))
        let isPrivate = privacy ?? store.privacyMode
        let displayState = store.displayState
        let stateChanged = displayState != menuBarTitleModel.displayState
        guard title != menuBarTitleModel.title || isPrivate != menuBarTitleModel.isPrivate || stateChanged else { return }
        if isPrivate || !layout.showsAmount {
            menuBarTitleModel.introRollStart = nil
        } else if playIntro && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let start = Date()
            menuBarTitleModel.introRollStart = start
            DispatchQueue.main.asyncAfter(deadline: .now() + MenuBarIntroRoll.duration) { [weak self] in
                guard let model = self?.menuBarTitleModel, model.introRollStart == start else { return }
                model.introRollStart = nil
            }
        }
        button.setAccessibilityLabel("牛马鼓励器")
        button.setAccessibilityValue(AppStore.privacySafeTitle(title, isPrivate: isPrivate))
        if menuBarTitleModel.isPrivate != isPrivate { menuBarTitleModel.isPrivate = isPrivate }
        if menuBarTitleModel.title != title { menuBarTitleModel.title = title }
        if stateChanged {
            menuBarTitleModel.displayState = displayState
        }
    }

    private func setMenuBarWidth(_ titleWidth: CGFloat) {
        if menuBarTitleWidth?.constant != titleWidth { menuBarTitleWidth?.constant = titleWidth }
        let itemWidth = max(24, titleWidth)
        if statusItem?.length != itemWidth { statusItem?.length = itemWidth }
    }

    @objc private func statusItemClicked() {
        hidePunchReminderForOverlay()
        hideUpdatePopupForNavigation()
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: store.contextMenuSummary, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let basisItem = NSMenuItem(title: "金额口径 · " + store.effectiveIncomeBasis.title, action: nil, keyEquivalent: "")
        let basisMenu = NSMenu()
        basisMenu.autoenablesItems = false
        for basis in IncomeBasis.allCases {
            let title = basis == .takeHome && !store.settings.payroll.enabled ? "到手（请先设置扣缴）" : basis.title
            let option = NSMenuItem(title: title, action: #selector(selectIncomeBasisFromMenu(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = basis.rawValue
            option.state = store.effectiveIncomeBasis == basis ? .on : .off
            option.isEnabled = basis == .gross || store.settings.payroll.enabled
            basisMenu.addItem(option)
        }
        basisItem.submenu = basisMenu
        menu.addItem(basisItem)

        let privacy = NSMenuItem(title: "隐私模式", action: #selector(togglePrivacyFromMenu), keyEquivalent: "")
        privacy.target = self
        privacy.state = store.privacyMode ? .on : .off
        menu.addItem(privacy)

        let settings = NSMenuItem(title: "设置…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出牛马鼓励器", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    private func showContextMenu() {
        guard !isTrackingContextMenu, let item = statusItem, let button = item.button else { return }
        isTrackingContextMenu = true
        // 让系统按被点击的菜单栏定位，兼顾内建屏和外接屏的高度差。
        item.menu = makeContextMenu()
        button.performClick(nil)
        item.menu = nil
        isTrackingContextMenu = false
        if wantsSettingsAfterContextMenu {
            wantsSettingsAfterContextMenu = false
            scheduleSettingsFromMenu()
        } else {
            schedulePunchReminderRefresh()
        }
    }

    @objc private func togglePrivacyFromMenu() { requestPrivacyToggle() }
    @objc private func selectIncomeBasisFromMenu(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let basis = IncomeBasis(rawValue: raw) else { return }
        store.selectIncomeBasis(basis)
        updateTitle()
        clock.bump()
    }
    @objc private func openSettingsFromMenu() {
        // 菜单可能在跟踪期间发出 action。等菜单关闭后再打开窗口。
        if isTrackingContextMenu {
            wantsSettingsAfterContextMenu = true
        } else {
            scheduleSettingsFromMenu()
        }
    }

    private func scheduleSettingsFromMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.showSettings(fromContextMenu: true)
        }
    }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private enum PrivacyPrompt {
        case create, createAndEnable, change, unlock

        var asksForCurrentPassword: Bool { self == .change || self == .unlock }

        var title: String {
            switch self {
            case .create: return "设置隐私密码"
            case .createAndEnable: return "请先设置隐私密码"
            case .change: return "更改隐私密码"
            case .unlock: return "关闭隐私模式"
            }
        }

        var detail: String {
            switch self {
            case .create, .change: return "关闭隐私模式时需要验证密码。"
            case .createAndEnable: return "设置密码后即可开启隐私模式。"
            case .unlock: return "输入隐私密码以恢复显示。"
            }
        }

        var fields: [String] {
            switch self {
            case .create, .createAndEnable: return ["新密码（4 至 64 个字符）", "确认新密码"]
            case .change: return ["当前密码", "新密码（4 至 64 个字符）", "确认新密码"]
            case .unlock: return ["隐私密码"]
            }
        }

        var confirmTitle: String {
            switch self {
            case .create, .change: return "保存密码"
            case .createAndEnable: return "设置并开启"
            case .unlock: return "解锁"
            }
        }
    }

    private func requestPrivacyToggle() {
        guard !showingModalPrompt else { return }
        if !store.hasPrivacyPassword {
            showPrivacyPrompt(store.privacyMode ? .create : .createAndEnable)
        } else if store.privacyMode {
            showPrivacyPrompt(.unlock)
        } else {
            _ = store.setPrivacyMode(true)
        }
    }

    private func showPrivacyPrompt(_ prompt: PrivacyPrompt) {
        runModalKeepingPopoverOpen { [weak self] in self?.runPrivacyPrompt(prompt) }
    }

    private func confirmClockOut(_ confirmed: @escaping () -> Void) {
        runModalKeepingPopoverOpen { [weak self] in
            let alert = NSAlert()
            alert.messageText = "确认打卡下班？"
            alert.informativeText = "确认后结算本段工时，并更新当天收入和等效时薪。"
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "确认下班").keyEquivalent = ""
            if alert.runModal() == .alertSecondButtonReturn {
                confirmed()
                self?.updateTitle()
            }
        }
    }

    private func confirmMoyuAddition(_ minutes: Int, confirmed: @escaping () -> Void) {
        runModalKeepingPopoverOpen { [weak self] in
            let alert = NSAlert()
            alert.messageText = "确认补记 \(minutes) 分钟？"
            alert.informativeText = "这段时间将加入今天的带薪摸鱼统计。"
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "确认补记").keyEquivalent = ""
            if alert.runModal() == .alertSecondButtonReturn {
                confirmed()
                self?.updateTitle()
                self?.clock.bump()
            }
        }
    }

    private func editPunchStart(_ saved: @escaping () -> Void) {
        runModalKeepingPopoverOpen { [weak self] in
            guard let self, let shift = self.store.punchLedger.active,
                  let range = self.store.punchStartEditRange() else { return }
            let timeLabel = shift.overtimeContinuation == true ? "加班开始时间" : "上班时间"

            let calendar = self.store.punchLedger.calendar
            let picker = NSDatePicker(frame: NSRect(x: 0, y: 0, width: 132, height: 26))
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = [.hourMinute]
            picker.calendar = calendar
            picker.timeZone = calendar.timeZone
            picker.locale = Locale(identifier: "zh_CN")
            picker.minDate = range.lowerBound
            picker.maxDate = range.upperBound
            picker.dateValue = min(max(shift.start, range.lowerBound), range.upperBound)
            picker.setAccessibilityLabel(timeLabel)

            let alert = NSAlert()
            alert.messageText = "修改\(timeLabel)"
            alert.informativeText = "保存后会重新计算当班收入和工时。"
            alert.accessoryView = picker
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            alert.window.initialFirstResponder = picker

            while alert.runModal() == .alertFirstButtonReturn {
                alert.window.endEditing(for: nil)
                if calendar.isDate(picker.dateValue, equalTo: shift.start, toGranularity: .minute) { return }
                let minute = calendar.dateInterval(of: .minute, for: picker.dateValue)?.start ?? picker.dateValue
                let start = max(range.lowerBound, minute)
                if let issue = self.store.editPunchStart(start, from: shift.start) {
                    alert.informativeText = issue.message
                } else {
                    self.updateTitle()
                    saved()
                    return
                }
            }
        }
    }

    private func runModalKeepingPopoverOpen(_ action: @escaping () -> Void) {
        guard !showingModalPrompt else { return }
        hidePunchReminderForOverlay()
        hideUpdatePopupForNavigation()
        workExpenseWindow?.close()
        showingModalPrompt = true
        let anchor = [onboardingPopover, popover].compactMap { $0 }.first { $0.isShown }
        let previousBehavior = anchor?.behavior
        anchor?.behavior = .applicationDefined

        // 先让 SwiftUI 的按钮或菜单动作返回，再打开模态窗口。
        DispatchQueue.main.async { [weak self, weak anchor] in
            guard let self else { return }
            defer {
                if let anchor, let previousBehavior, anchor.isShown {
                    anchor.contentViewController?.view.window?.makeKey()
                    anchor.behavior = previousBehavior
                }
                self.showingModalPrompt = false
                self.schedulePunchReminderRefresh()
            }
            self.activate()
            action()
        }
    }

    private func runPrivacyPrompt(_ prompt: PrivacyPrompt) {
        var issue: PrivacyPasswordIssue?
        while true {
            let alert = NSAlert()
            alert.messageText = prompt.title
            alert.informativeText = issue?.message ?? prompt.detail
            alert.addButton(withTitle: prompt.confirmTitle)
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            if prompt.asksForCurrentPassword {
                alert.addButton(withTitle: "忘记密码…").keyEquivalent = ""
            }

            let labels = prompt.fields
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 245, height: CGFloat(labels.count * 31)))
            let fields = labels.enumerated().map { index, label in
                let field = NSSecureTextField(frame: NSRect(x: 0, y: CGFloat((labels.count - 1 - index) * 31),
                                                           width: 245, height: 24))
                field.placeholderString = label
                field.setAccessibilityLabel(label)
                accessory.addSubview(field)
                return field
            }
            for (field, next) in zip(fields, fields.dropFirst()) { field.nextKeyView = next }
            alert.accessoryView = accessory
            alert.window.initialFirstResponder = fields.first
            let response = alert.runModal()
            if prompt.asksForCurrentPassword && response == .alertThirdButtonReturn {
                if confirmFactoryReset() && restoreFactoryDefaults() { return }
                issue = nil
                continue
            }
            guard response == .alertFirstButtonReturn else { return }
            alert.window.endEditing(for: nil)

            switch prompt {
            case .create, .createAndEnable:
                issue = store.setPrivacyPassword(fields[0].stringValue, confirmation: fields[1].stringValue)
                if issue == nil && prompt == .createAndEnable { issue = store.setPrivacyMode(true) }
            case .change:
                issue = store.setPrivacyPassword(fields[1].stringValue, confirmation: fields[2].stringValue,
                                                 currentPassword: fields[0].stringValue)
            case .unlock:
                issue = store.setPrivacyMode(false, password: fields[0].stringValue)
            }
            if issue == nil { return }
        }
    }

    private func confirmFactoryReset() -> Bool {
        let warning = NSAlert()
        warning.alertStyle = .warning
        warning.messageText = "忘记隐私密码？"
        warning.informativeText = "恢复出厂设置后可以重新设置密码。薪资、五险一金、个税、作息、头像和本地记录都会被清空。"
        warning.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        warning.addButton(withTitle: "继续恢复").keyEquivalent = ""
        guard warning.runModal() == .alertSecondButtonReturn else { return false }

        let confirmation = NSAlert()
        confirmation.alertStyle = .critical
        confirmation.messageText = "确认恢复出厂设置？"
        confirmation.informativeText = "所有应用数据和隐私密码都将被清空。此操作无法撤销。"
        confirmation.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let reset = confirmation.addButton(withTitle: "恢复出厂设置")
        reset.keyEquivalent = ""
        reset.hasDestructiveAction = true
        return confirmation.runModal() == .alertSecondButtonReturn
    }

    private func restoreFactoryDefaults() -> Bool {
        guard let domain = Bundle.main.bundleIdentifier else {
            showFactoryResetError("无法定位本机的应用设置，本次恢复未执行。")
            return false
        }
        if LoginItem.isRegistered && !LoginItem.set(false) && LoginItem.isRegistered {
            showFactoryResetError("系统未能关闭开机自启，本次恢复未执行。请重试。")
            return false
        }

        if let window = settingsWindow {
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
            settingsSession?.revert()
            window.close()
        }
        punchCalendarWindow?.close()
        workExpenseWindow?.close()
        for panel in [popover, onboardingPopover].compactMap({ $0 }) {
            panel.animates = false
            panel.close()
        }
        popover = nil
        onboardingPopover = nil
        incomeConfetti.cancel()
        encouragementEffect.cancel()
        punchReminderPopup.dismiss(animated: false)
        updateReminderPopup.dismiss(animated: false)
        softwareUpdater.dismissPrompt(rememberVersion: false)
        shownPunchReminder = nil
        incomeMilestones = IncomeMilestoneTracker()
        encouragementTracker = WorkEncouragementTracker()
        clock.dashboardVisible = false
        menuBarTitleModel.introRollStart = nil
        dailyAdvice.reset()
        store.restoreFactoryDefaults(in: domain)
        updateTitle()
        clock.bump()
        DispatchQueue.main.async { [weak self] in self?.showWelcome() }
        return true
    }

    private func showFactoryResetError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "暂时无法恢复出厂设置"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - 弹出面板

    private func dashboardContent(resize: @escaping (DashboardResizeRequest) -> Void = { _ in }) -> some View {
        PopoverRoot(resize: resize)
            .environmentObject(store)
            .environmentObject(clock)
            .environmentObject(actions)
    }

    /// 第一次点开时才创建，省内存也省电
    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        actions.dashboardDisclosureFraction = { [weak self, weak popover] in
            guard let reveal = self?.dashboardReveal, let window = popover?.contentViewController?.view.window else { return nil }
            let visible = window.frame.height - reveal.inset - reveal.range.lowerBound
            return min(max(visible / (reveal.range.upperBound - reveal.range.lowerBound), 0), 1)
        }
        let hosting = NSHostingController(rootView: dashboardContent { [weak self, weak popover] request in
            DispatchQueue.main.async {
                guard let self, let popover else { return }
                self.resizeDashboard(popover, to: request)
            }
        })
        hosting.sizingOptions = []
        popover.contentViewController = hosting
        return popover
    }

    private func resizeDashboard(_ popover: NSPopover, to request: DashboardResizeRequest) {
        guard popover.isShown, request.height > 0 else { return }
        let pending = dashboardResize
        let view = popover.contentViewController?.view
        let window = view?.window
        let inset = pending?.inset ?? window.flatMap { window in
            view.map { window.frame.height - $0.bounds.height }
        } ?? 0
        if let range = request.revealRange, range.lowerBound < range.upperBound {
            dashboardReveal = (range, inset)
        }
        guard request.height != (pending?.height ?? popover.contentSize.height) else { return }
        let size = NSSize(width: PopoverRoot.width, height: request.height)
        guard let window, request.animated || pending != nil else {
            setDashboardContentSize(size, of: popover)
            return
        }

        // 原生窗体每次只接收一个目标尺寸，避免逐帧触发弹窗定位和阴影重绘。
        let height = size.height + inset
        var frame = window.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        let id = UUID()
        dashboardResize = (size.height, inset, id)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = request.animated ? MoyuRevealMotion.duration : 0
            context.timingFunction = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1)
            window.animator().setFrame(frame, display: false)
        } completionHandler: { [weak self, weak popover] in
            DispatchQueue.main.async {
                guard let self, self.dashboardResize?.id == id else { return }
                self.dashboardResize = nil
                guard let popover, popover.isShown else { return }
                self.setDashboardContentSize(size, of: popover)
            }
        }
    }

    private func setDashboardContentSize(_ size: CGSize, of popover: NSPopover) {
        let animates = popover.animates
        popover.animates = false
        popover.contentSize = size
        popover.animates = animates
    }

    private func togglePopover() {
        if onboardingPopover?.isShown == true {
            onboardingPopover?.performClose(nil)
        } else if popover?.isShown == true {
            workExpenseWindow?.close()
            popover?.performClose(nil)
        } else {
            showPopover()
        }
    }

    func showPopover() {
        hidePunchReminderForOverlay()
        hideUpdatePopupForNavigation()
        if focusOnboarding() { return }
        if !store.isConfigured {
            showWelcome(startsWithSetup: !store.shouldShowWelcome)
            return
        }
        guard let button = statusItem?.button else { return }
        let popover: NSPopover
        if let existing = self.popover {
            popover = existing
        } else {
            let created = makePopover()
            self.popover = created
            popover = created
        }
        popover.appearance = NSApp.effectiveAppearance
        store.refresh()
        updateTitle()

        if !popover.isShown {
            let size = NSHostingView(rootView: dashboardContent()).fittingSize
            popover.contentSize = NSSize(width: PopoverRoot.width, height: size.height.rounded(.up))
        }

        clock.bump()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        clock.dashboardVisible = popover.isShown
        popover.contentViewController?.view.window?.makeKey()
        activate()
    }

    private func activate() {
        NSApp.activate()
    }

    func popoverDidShow(_ notification: Notification) {
        if notification.object as? NSPopover === popover {
            clock.dashboardVisible = true
        }
    }

    func popoverWillClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover {
            workExpenseWindow?.close()
            popoverBehaviorBeforeExpense = nil
            dashboardResize = nil
            dashboardReveal = nil
            clock.dashboardVisible = false
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === onboardingPopover {
            onboardingPopover = nil
        }
        store.refresh()
        schedulePunchReminderRefresh()
    }

    private func handleSetupDone(firstSetup: Bool) {
        onboardingPopover?.performClose(nil)
        popover?.performClose(nil)
        store.refresh()
        dailyAdvice.update(store: store, at: store.now)
        updateTitle(playIntro: firstSetup)
    }

    // MARK: - 欢迎弹窗

    private func showWelcome(startsWithSetup: Bool = false) {
        if focusOnboarding() { return }
        guard let button = statusItem?.button, button.window?.isVisible == true else { return }
        popover?.performClose(nil)

        let guide = NSPopover()
        guide.behavior = .transient
        guide.animates = true
        guide.delegate = self
        guide.appearance = NSApp.effectiveAppearance
        guide.contentViewController = NSHostingController(
            rootView: OnboardingPopoverView(
                startsWithSetup: startsWithSetup,
                chooseAvatar: { [weak self] didChoose in self?.chooseProfileAvatar(didChoose) },
                resize: { [weak guide] size in guide?.contentSize = size }
            )
            .environmentObject(store)
            .environmentObject(actions)
        )
        guide.contentSize = startsWithSetup ? SetupView.profileSize : WelcomeView.popoverSize
        onboardingPopover = guide
        activate()
        guide.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if focusOnboarding() {
            store.markWelcomeShown()
        } else {
            onboardingPopover = nil
        }
    }

    private func focusOnboarding() -> Bool {
        guard let guide = onboardingPopover, guide.isShown else { return false }
        guide.contentViewController?.view.window?.makeKey()
        activate()
        return true
    }

    private func chooseProfileAvatar(_ didChoose: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择头像"
        panel.prompt = "选用"
        panel.allowedContentTypes = [.image]
        let finish: (NSApplication.ModalResponse) -> Void = { [weak panel] response in
            if response == .OK, let url = panel?.url { didChoose(url) }
        }

        if let guide = onboardingPopover, guide.isShown {
            guide.behavior = .applicationDefined
            panel.begin { [weak guide] response in
                guard let guide, guide.isShown else { return }
                guide.contentViewController?.view.window?.makeKey()
                guide.behavior = .transient
                finish(response)
            }
        } else if let window = settingsWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        }
    }

    private func openOnboardingFromSettings() {
        guard let window = settingsWindow, let session = settingsSession,
              window.attachedSheet == nil else { return }
        let proceed: (Bool) -> Void = { [weak self, weak window] confirmed in
            guard confirmed else { return }
            window?.close()
            DispatchQueue.main.async { [weak self] in self?.showWelcome() }
        }
        if session.hasChanges {
            resolveSettingsEdits(in: window, session: session, completion: proceed)
        } else {
            proceed(true)
        }
    }

    // MARK: - 自费上班支出弹窗

    private func showWorkExpenseEditor() {
        guard store.canRecordWorkExpense else { return }
        hidePunchReminderForOverlay()
        hideUpdatePopupForNavigation()
        if let existing = workExpenseWindow {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        if let popover, popover.isShown, popoverBehaviorBeforeExpense == nil {
            popoverBehaviorBeforeExpense = popover.behavior
            popover.behavior = .applicationDefined
        }

        let hosting = NSHostingController(rootView: WorkExpensePopupView(
            onChanged: { [weak self] in self?.clock.bump() },
            close: { [weak self] in self?.workExpenseWindow?.close() }
        ).environmentObject(store))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: WorkExpensePopupView.width, height: WorkExpensePopupView.height),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = "自费上班支出"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        let titlebarHeight = window.frame.height - window.contentLayoutRect.height
        let contentSize = NSSize(width: WorkExpensePopupView.width, height: WorkExpensePopupView.height + titlebarHeight)
        window.setContentSize(contentSize)
        positionWorkExpenseWindow(window)
        workExpenseWindow = window
        activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func positionWorkExpenseWindow(_ window: NSWindow) {
        guard let popoverWindow = popover?.isShown == true ? popover?.contentViewController?.view.window : nil,
              let screen = popoverWindow.screen ?? NSScreen.main else {
            window.center()
            return
        }
        window.level = NSWindow.Level(rawValue: max(popoverWindow.level.rawValue, NSWindow.Level.floating.rawValue))
        let bounds = screen.visibleFrame
        let size = window.frame.size
        let gap: CGFloat = 10
        let leftCandidate = popoverWindow.frame.minX - size.width - gap
        let rightCandidate = popoverWindow.frame.maxX + gap
        let x: CGFloat
        if leftCandidate >= bounds.minX + 8 {
            x = leftCandidate
        } else if rightCandidate + size.width <= bounds.maxX - 8 {
            x = rightCandidate
        } else {
            x = min(max(popoverWindow.frame.midX - size.width / 2, bounds.minX + 8), bounds.maxX - size.width - 8)
        }
        let y = min(max(popoverWindow.frame.minY, bounds.minY + 8), bounds.maxY - size.height - 8)
        window.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    // MARK: - 打卡日历

    private func showPunchCalendar() {
        hideUpdatePopupForNavigation()
        workExpenseWindow?.close()
        popover?.performClose(nil)
        store.refresh()
        dailyAdvice.update(store: store, at: store.now)
        if punchCalendarWindow == nil {
            let hosting = NSHostingController(rootView: PunchCalendarView()
                .environmentObject(store)
                .environmentObject(actions)
                .environmentObject(dailyAdvice))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: PunchCalendarView.width, height: PunchCalendarView.height),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.title = "打卡日历"
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.contentViewController = hosting
            let titlebarHeight = window.frame.height - window.contentLayoutRect.height
            window.setContentSize(NSSize(width: PunchCalendarView.width, height: PunchCalendarView.height + titlebarHeight))
            window.center()
            punchCalendarWindow = window
        }
        guard let window = punchCalendarWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - 设置窗口

    func showSettings(fromContextMenu: Bool = false, showPunchLedger: Bool = false) {
        hideUpdatePopupForNavigation()
        workExpenseWindow?.close()
        if fromContextMenu {
            for panel in [onboardingPopover, popover].compactMap({ $0 }) where panel.isShown {
                let animates = panel.animates
                panel.animates = false
                panel.close()
                panel.animates = animates
            }
            schedulePunchReminderRefresh()
        } else {
            if focusOnboarding() { return }
            popover?.performClose(nil)
        }

        if settingsWindow == nil {
            let session = SettingsSession(store: store) { [weak self] in
                self?.updateTitle()
                self?.updateWorkEncouragement()
                self?.updatePunchReminder()
                self?.clock.bump()
            }
            let hosting = NSHostingController(
                rootView: SettingsView(
                    session: session,
                    store: store,
                    softwareUpdater: softwareUpdater,
                    closeAndShowSetup: { [weak self] in
                        self?.settingsWindow?.close()
                        self?.showPopover()
                    },
                    openOnboarding: { [weak self] in self?.openOnboardingFromSettings() },
                    previewEncouragement: { [weak self] in self?.showEncouragement() },
                    previewPunchReminder: { [weak self] kind in self?.previewPunchReminder(kind) },
                    previewUpdatePrompt: { [weak self] in self?.softwareUpdater.previewPrompt() },
                    chooseAvatar: { [weak self] didChoose in self?.chooseProfileAvatar(didChoose) }
                )
                .environmentObject(actions)
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 670, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            window.title = "牛马鼓励器 · 设置"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 580, height: 470)
            window.contentViewController = hosting
            window.setContentSize(NSSize(width: 670, height: 560))
            window.center()
            window.setFrameAutosaveName("NiumaSettings")
            settingsSession = session
            settingsWindow = window
        }

        guard let window = settingsWindow else { return }
        if showPunchLedger { settingsSession?.showPunchLedger() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if fromContextMenu {
            // 菜单栏应用可能没有获得当前前台应用的激活权。
            NSApp.activate(ignoringOtherApps: true)
            window.orderFrontRegardless()
        } else {
            activate()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === settingsWindow, let session = settingsSession, session.hasChanges else { return true }
        guard sender.attachedSheet == nil else { return false }
        resolveSettingsEdits(in: sender, session: session) { [weak sender] close in
            if close { sender?.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === workExpenseWindow {
            workExpenseWindow = nil
            if let behavior = popoverBehaviorBeforeExpense {
                popoverBehaviorBeforeExpense = nil
                if !showingModalPrompt, let popover, popover.isShown {
                    popover.behavior = behavior
                    popover.contentViewController?.view.window?.makeKey()
                }
            }
            schedulePunchReminderRefresh()
            return
        }
        if window === punchCalendarWindow {
            punchCalendarWindow = nil
            return
        }
        guard window === settingsWindow else { return }
        settingsWindow = nil
        settingsSession = nil
    }

    private func resolveSettingsEdits(in window: NSWindow, session: SettingsSession,
                                      completion: @escaping (Bool) -> Void) {
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "有未应用的修改"
        alert.informativeText = "可以继续编辑、放弃修改，或应用后关闭。"
        alert.addButton(withTitle: "继续编辑").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "放弃修改")
        if session.issue == nil {
            alert.addButton(withTitle: "应用并关闭")
        } else {
            alert.informativeText = "当前设置有未填写或无效的项目。可以继续编辑或放弃修改。"
        }
        alert.beginSheetModal(for: window) { result in
            switch result {
            case .alertSecondButtonReturn:
                session.revert()
                completion(true)
            case .alertThirdButtonReturn:
                completion(session.apply())
            default:
                completion(false)
            }
        }
    }

    // MARK: - 心跳

    private func startTimer() {
        let timer = Timer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func tick() {
        store.refresh()
        dailyAdvice.update(store: store, at: store.now)
        updateTitle()
        updateIncomeCelebration()
        updateWorkEncouragement()
        updatePunchReminder()
        updateUpdateReminder()
        if popover?.isShown == true { clock.bump() }
    }

    private func hideUpdatePopupForNavigation() {
        if let prompt = softwareUpdater.activePrompt, prompt.isDismissible {
            softwareUpdater.dismissPrompt(rememberVersion: false)
        }
        updateReminderPopup.dismiss()
    }

    private func updateUpdateReminder() {
        guard let button = statusItem?.button else { return }
        guard let prompt = softwareUpdater.activePrompt else {
            if updateReminderPopup.isVisible {
                updateReminderPopup.dismiss()
            }
            return
        }

        let blockedByOverlay = showingModalPrompt || isTrackingContextMenu
            || settingsWindow?.attachedSheet != nil
            || popover?.isShown == true || onboardingPopover?.isShown == true
            || workExpenseWindow?.isVisible == true

        if updateReminderPopup.isVisible {
            if blockedByOverlay && !prompt.isPreview {
                hideUpdatePopupForNavigation()
            } else {
                updateReminderPopup.update(prompt: prompt)
                updateReminderPopup.align(to: button)
            }
            return
        }

        guard !blockedByOverlay, !punchReminderPopup.isVisible else { return }
        presentUpdateReminder(forceFocus: false)
    }

    private func presentUpdateReminder(forceFocus: Bool) {
        guard let button = statusItem?.button, let prompt = softwareUpdater.activePrompt else { return }
        if forceFocus {
            hidePunchReminderForOverlay()
        }
        if updateReminderPopup.isVisible {
            updateReminderPopup.update(prompt: prompt)
            updateReminderPopup.align(to: button)
            return
        }
        _ = updateReminderPopup.present(
            from: button,
            prompt: prompt,
            primaryAction: { [weak self] in
                self?.softwareUpdater.performPrimaryPromptAction()
            },
            cancelDownload: { [weak self] in
                self?.softwareUpdater.cancelPromptDownload()
            },
            dismiss: { [weak self] userInitiated in
                self?.softwareUpdater.dismissPrompt(rememberVersion: userInitiated)
                self?.schedulePunchReminderRefresh()
            }
        )
    }

    private func hidePunchReminderForOverlay() {
        shownPunchReminder = nil
        punchReminderPopup.dismiss(animated: false)
    }

    private func schedulePunchReminderRefresh() {
        DispatchQueue.main.async { [weak self] in
            self?.updatePunchReminder()
        }
    }

    private func updatePunchReminder() {
        guard let button = statusItem?.button else { return }
        if punchReminderPopup.isVisible {
            if let reminder = shownPunchReminder {
                if !store.canUsePunchReminder(reminder, at: store.now) {
                    shownPunchReminder = nil
                    punchReminderPopup.dismiss()
                } else {
                    let warning = reminder.kind == .clockOut && (store.remainingTargetWorkDuration(at: store.now) ?? 0) > 0
                    punchReminderPopup.update(warning: warning)
                    punchReminderPopup.align(to: button)
                }
            } else {
                punchReminderPopup.align(to: button)
            }
        }
        guard !punchReminderPopup.isVisible else { return }
        shownPunchReminder = nil
        guard !showingModalPrompt, !isTrackingContextMenu, settingsWindow?.attachedSheet == nil,
              popover?.isShown != true, onboardingPopover?.isShown != true, workExpenseWindow?.isVisible != true,
              !updateReminderPopup.isVisible,
              let reminder = store.scheduledPunchReminder(at: store.now) else { return }
        let warning = reminder.kind == .clockOut && (store.remainingTargetWorkDuration(at: store.now) ?? 0) > 0
        if punchReminderPopup.present(
            from: button,
            kind: reminder.kind,
            minutes: reminder.minutes,
            warning: warning,
            punch: { [weak self] in
                self?.performQuickPunch(reminder)
            },
            dismiss: { [weak self] in
                self?.dismissPunchReminder(reminder)
            }
        ) {
            shownPunchReminder = reminder
        }
    }

    private func dismissPunchReminder(_ reminder: PunchReminder) {
        shownPunchReminder = nil
        store.markPunchReminderShown(reminder)
    }

    private func previewPunchReminder(_ kind: PunchReminder.Kind) {
        guard let button = statusItem?.button else { return }
        hideUpdatePopupForNavigation()
        shownPunchReminder = nil
        let minutes = kind == .clockIn ? store.startMinutes : store.endMinutes
        punchReminderPopup.present(from: button, kind: kind, minutes: minutes)
    }

    private func performQuickPunch(_ reminder: PunchReminder) {
        shownPunchReminder = nil
        let date = Date()
        guard store.canUsePunchReminder(reminder, at: date) else { return }
        let issue = reminder.kind == .clockIn ? store.clockIn(at: date) : store.clockOut(at: date)
        if let issue {
            runModalKeepingPopoverOpen {
                let alert = NSAlert()
                alert.messageText = "打卡未保存"
                alert.informativeText = issue.message
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
        } else {
            store.markPunchReminderShown(reminder)
            updateTitle()
            clock.bump()
        }
    }

    private func updateIncomeCelebration() {
        let enabled = store.incomeCelebrationEnabled && store.isConfigured && store.status != .annualLeave
        let multiplier = enabled
            ? store.incomeMultiplier(for: store.effectiveIncomeBasis, payroll: store.settings.payroll)
            : 1
        let reached = incomeMilestones.shouldCelebrate(
            earned: store.todayEarned, day: AppStore.dayKey(store.now), enabled: enabled,
            step: store.incomeCelebrationStep, revision: store.incomeSettingsRevision,
            incomeMultiplier: multiplier
        )
        if reached, let button = statusItem?.button { incomeConfetti.present(from: button) }
    }

    private func updateWorkEncouragement() {
        if encouragementTracker.shouldEncourage(in: store) {
            showEncouragement()
        }
    }

    private func showEncouragement() {
        guard let button = statusItem?.button else { return }
        let subtitle: String
        if store.privacyMode {
            subtitle = "继续保持"
        } else if store.displayState == .status(.offWork) {
            subtitle = WorkStatus.offWork.label
        } else if store.status == .working {
            subtitle = "距下班 " + Fmt.remaining(store.secondsToOffWork)
        } else if store.status == .offWork {
            subtitle = "待打卡"
        } else {
            subtitle = store.status.label
        }
        encouragementEffect.present(from: button, subtitle: subtitle)
    }

    private func wireActions() {
        actions.openSettings = { [weak self] in self?.showSettings() }
        actions.openPunchCalendar = { [weak self] in self?.showPunchCalendar() }
        actions.openPunchLedger = { [weak self] in self?.showSettings(showPunchLedger: true) }
        actions.openWorkExpenseEditor = { [weak self] in self?.showWorkExpenseEditor() }
        actions.confirmClockOut = { [weak self] confirmed in self?.confirmClockOut(confirmed) }
        actions.confirmMoyuAddition = { [weak self] minutes, confirmed in self?.confirmMoyuAddition(minutes, confirmed: confirmed) }
        actions.editPunchStart = { [weak self] saved in self?.editPunchStart(saved) }
        actions.closePopover = { [weak self] in self?.popover?.performClose(nil) }
        actions.togglePrivacy = { [weak self] in self?.requestPrivacyToggle() }
        actions.finishSetup = { [weak self] firstSetup in self?.handleSetupDone(firstSetup: firstSetup) }
        actions.managePrivacyPassword = { [weak self] in
            guard let self else { return }
            self.showPrivacyPrompt(self.store.hasPrivacyPassword ? .change : .create)
        }
    }
}
