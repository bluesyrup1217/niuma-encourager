import Combine
import Foundation

@main
struct SettingsTests {
    @MainActor
    static func main() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }

        let suite = "com.niuma.settings-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstLaunch = AppStore(defaults: defaults)
        expect(firstLaunch.shouldShowWelcome, "首次启动应显示欢迎窗")
        firstLaunch.markWelcomeShown()
        expect(!AppStore(defaults: defaults).shouldShowWelcome, "展示后重启不应再次欢迎")
        expect(!firstLaunch.hasConfiguredIncome, "仅打开引导不算完成首次配置")
        var earlySettings = firstLaunch.settings
        earlySettings.profile.nickname = "新用户"
        expect(firstLaunch.applySettings(earlySettings) == nil && !AppStore(defaults: defaults).hasConfiguredIncome,
               "首次配置收入前保存其他设置不应消耗一次性动效")
        earlySettings.monthlySalary = 12000
        expect(firstLaunch.applySettings(earlySettings) == nil && firstLaunch.hasConfiguredIncome,
               "首次配置收入后应记录完成状态")
        firstLaunch.resetAll()
        expect(AppStore(defaults: defaults).hasConfiguredIncome, "重设月薪不能重播首次动效")
        defaults.removeObject(forKey: "hasShownWelcome")
        defaults.removeObject(forKey: "hasConfiguredIncome")
        defaults.set(12800.0, forKey: "salary")
        let workMorning = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 12, hour: 10))!
        let store = AppStore(defaults: defaults, now: workMorning, fetchWorkdayYear: { _ in .unavailable })
        expect(!store.shouldShowWelcome, "已有旧版设置的用户升级时不应显示欢迎窗")
        expect(store.hasConfiguredIncome, "旧版已配置用户不应播放首次动效")
        let original = store.settings
        var applied = 0
        var loginRequests = 0
        var snapshots: [AppSettings] = []
        let observer = store.$settings.dropFirst().sink { snapshots.append($0) }
        let session = SettingsSession(store: store, loginStatus: { false }, setLogin: { _ in
            loginRequests += 1
            return false
        }) {
            applied += 1
        }
        defer { observer.cancel() }

        session.draft.salary = "１８,０００.５０"
        session.draft.start = "8：30"
        session.draft.end = "17:00"
        session.draft.values.menuBarMode = .hourly
        session.draft.emoji = "🧑🏽‍💻"
        session.draft.values.workdaySyncEnabled = true
        expect(session.hasChanges && session.issue == nil, "合法的粘贴金额与班次应可应用")
        expect(store.settings == original && !store.isWorkdaySyncing && snapshots.isEmpty,
               "草稿不能影响正在运行的计薪、顶栏或联网")
        expect(AppStore(defaults: defaults).settings == original, "草稿不能写入本机设置")

        session.draft.end = "08:00"
        expect(session.issue == .schedule && !session.apply(), "下班早于上班时拒绝整组修改")
        session.draft.end = "17:00"
        session.draft.lunchStart = "07:00"
        expect(session.issue == .lunch && !session.apply(), "班次外的午休不能应用")
        session.draft.lunchStart = "12:00"
        session.draft.values.weekdays = []
        expect(session.issue == .weekdays && !session.apply(), "不能应用空出勤日")
        session.draft.values.weekdays = original.weekdays
        session.draft.values.launchAtLogin = true
        expect(!session.apply() && session.feedback == .loginFailed, "系统拒绝开机自启时应报告失败")
        expect(loginRequests == 1 && store.settings == original && session.hasChanges,
               "失败时应完整保留草稿和当前设置")
        expect(defaults.object(forKey: "workdayCalendarLastAttempt") == nil,
               "应用失败不能触发同步")

        session.draft.values.launchAtLogin = false
        expect(session.apply() && applied == 1 && !session.hasChanges, "有效草稿应一次应用")
        expect(snapshots == [store.settings] && store.incomeSettingsRevision == 1,
               "应用应发布一个完整快照并重建计薪基线")
        expect(store.monthlySalary == 18000.50 && store.startMinutes == 510
               && store.dailyWorkSeconds == 27000 && store.menuBarMode == .hourly,
               "应使用整组新参数计薪和显示")
        expect(store.menuBarTitle.hasPrefix("🧑🏽‍💻 "), "已应用的复合 Emoji 应出现在顶栏")
        expect(store.workdaySyncEnabled && defaults.object(forKey: "workdayCalendarLastAttempt") != nil,
               "启用同步应在应用后开始联网流程")
        expect(AppStore(defaults: defaults).settings == store.settings, "重新打开应读取已应用的参数")

        session.draft.salary = "1,2"
        expect(session.issue == .salary && !session.apply(), "不能把部分输入误读为有效月薪")
        session.revert()
        expect(!session.hasChanges && store.monthlySalary == 18000.50, "撤销应恢复上次应用后的设置")

        session.draft.emoji = "🐱🐶"
        expect(session.issue == .emoji && !session.apply(), "顶栏只接受一个 Emoji")
        session.draft.emoji = "1"
        expect(session.issue == .emoji && !session.apply(), "普通数字不能作为 Emoji")
        session.draft.emoji = "1️⃣"
        session.draft.values.menuBarMode = .iconOnly
        expect(session.apply() && store.menuBarTitle == "1️⃣", "仅图标模式也应使用已保存的自定义 Emoji")

        session.draft.celebrationStep = "无效"
        expect(session.issue == .celebration, "启用礼炮时应校验金额")
        session.draft.celebrationStep = "1.5"
        expect(session.issue == .celebration && !session.apply(), "礼炮间隔只接受整元")
        session.draft.values.incomeCelebrationEnabled = false
        expect(session.apply() && !store.incomeCelebrationEnabled && store.incomeCelebrationStep == 100,
               "关闭礼炮时应保留上次有效的触发间隔")

        session.draft.values.workEncouragementEnabled = true
        session.draft.encouragementMinutes = "1.5"
        expect(session.issue == .encouragement && !session.apply(), "定时加油只接受整数分钟")
        session.draft.encouragementMinutes = "１０"
        expect(session.apply() && store.settings.workEncouragementEnabled && store.settings.encouragementMinutes == 10,
               "应用后应启用定时加油并保存分钟间隔")
        expect(AppStore(defaults: defaults).settings == store.settings, "重启后应保留加油设置")

        verifyPayroll()
        verifyHousingFundAccrual()
        verifyMenuBarPhases()
        verifyProfile()
        print("设置草稿与应用测试通过")
    }

    private static func verifyHousingFundAccrual() {
        let suite = "com.niuma.housing-accrual-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func date(_ hour: Int, _ minute: Int = 0, day: Int = 12) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: day, hour: hour, minute: minute))!
        }
        func expect(_ expected: Double, _ store: AppStore) {
            guard let actual = store.todayHousingFundAccrued, abs(actual - expected) < 0.000_001 else {
                fatalError("公积金累计金额不符合计薪进度")
            }
        }

        let store = AppStore(defaults: defaults, now: date(10))
        var settings = store.settings
        settings.monthlySalary = 20_000
        settings.payroll.enabled = true
        settings.payroll[.housing] = ContributionRule(base: 10_000, minimum: 12_000, maximum: 15_000,
                                                      employeePercent: 7, employeeFixed: 20, employerPercent: 6)
        precondition(store.applySettings(settings) == nil && store.todayHousingFundAccrued == nil,
                     "税前模式不显示公积金累计")
        store.selectIncomeBasis(.takeHome)
        let daily = 1580 / Double(store.workdaysThisMonth)
        expect(daily / 8, store)
        store.refresh(at: date(10, 1))
        expect(daily * 61 / 480, store)
        store.refresh(at: date(12))
        expect(daily * 3 / 8, store)
        store.refresh(at: date(12, 30))
        expect(daily * 3 / 8, store)
        store.refresh(at: date(19))
        expect(daily, store)
        store.refresh(at: date(8, day: 13))
        expect(0, store)
        store.refresh(at: date(10, day: 16))
        expect(0, store)
        store.refresh(at: date(10))

        settings.payroll[.housing].employerPercent = nil
        precondition(store.applySettings(settings) == nil, "应能使用仅填写个人比例的旧设置")
        expect(860 / Double(store.workdaysThisMonth) / 8, store)
        precondition(store.setPrivacyPassword("测试密码", confirmation: "测试密码") == nil
                     && store.setPrivacyMode(true) == nil && store.todayHousingFundAccrued == nil,
                     "隐私模式应隐藏公积金累计")
    }

    private static func verifyProfile() {
        let suite = "com.niuma.profile-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(12000.0, forKey: "salary")
        guard let avatar = ProfileImage.thumbnail(from: URL(fileURLWithPath: "Assets/AppIcon.png")) else {
            fatalError("有效图片应能导入")
        }
        defaults.set(avatar, forKey: "profileAvatar")
        defaults.set(avatar, forKey: "profileAvatarV2")
        let store = AppStore(defaults: defaults)
        let session = SettingsSession(store: store, loginStatus: { false }) {}
        precondition(store.settings.profile.displayName == "牛马1号" && store.settings.profile.avatarData == nil,
                     "有自定义头像的旧版用户升级后应显示新版默认头像")
        session.draft.values.profile.avatarData = avatar
        session.draft.values.profile.nickname = String(repeating: "牛", count: PersonalProfile.nicknameLimit + 1)
        precondition(session.issue == .nickname && !session.apply() && store.settings.profile.avatarData == nil,
                     "无效昵称不能提交，头像应留在草稿中")
        session.draft.values.profile.nickname = "  测试牛马  "
        precondition(session.apply() && AppStore(defaults: defaults).settings.profile ==
                     PersonalProfile(nickname: "测试牛马", avatarData: avatar), "升级后选择的新头像和昵称应跨重启保留")
        session.draft.values.profile.avatarData = nil
        session.draft.values.profile.nickname = " "
        precondition(session.apply() && AppStore(defaults: defaults).settings.profile == PersonalProfile(),
                     "恢复默认头像和空昵称应正确生效")
        precondition(ProfileImage.thumbnail(from: URL(fileURLWithPath: "AGENTS.md")) == nil,
                     "无法解码的文件不能作为头像")
    }

    private static func verifyMenuBarPhases() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        let suite = "com.niuma.menubar-phases." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(12000.0, forKey: "salary")
        func storeAt(_ hour: Int, _ minute: Int = 0, day: Int = 12) -> AppStore {
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: day,
                                                                  hour: hour, minute: minute))!
            return AppStore(defaults: defaults, now: date)
        }

        let startOfLunch = storeAt(12)
        let midLunch = storeAt(12, 30)
        let scheduleEnd = storeAt(18)
        expect(storeAt(11, 59).displayState == .status(.working) && startOfLunch.displayState == .lunch
               && storeAt(13).displayState == .status(.working) && scheduleEnd.displayState == .status(.working)
               && storeAt(9, day: 13).displayState == .status(.working),
               "到排班下班时间应继续显示计薪卡片")
        expect(storeAt(11, 59).menuBarTitle.hasPrefix("🐂 ¥")
               && startOfLunch.menuBarTitle == "🍱 午休中",
               "午休开始时应切换到午休图标和状态")
        expect(startOfLunch.todayEarned == midLunch.todayEarned && storeAt(13).menuBarTitle.hasPrefix("🐂 ¥"),
               "午休时计薪应暂停，并在午休结束时恢复金额显示")
        expect(scheduleEnd.todayEarned == scheduleEnd.dayRate && scheduleEnd.todayProgress == 1
               && scheduleEnd.menuBarTitle.hasPrefix("🐂 ¥") && scheduleEnd.menuBarTitle == storeAt(19).menuBarTitle,
               "到点应冻结日薪和进度，打卡前保留金额")
        let offWork = storeAt(17)
        expect(offWork.clockIn(at: storeAt(9).now) == nil && offWork.clockOut(at: offWork.now) == nil
               && offWork.displayState == .status(.offWork) && offWork.menuBarTitle == "🏠 已下班"
               && offWork.menuBarTitle == storeAt(19).menuBarTitle,
               "确认打卡下班时应立即切换到下班状态")
        expect(storeAt(12, day: 16).menuBarTitle == "🐂 休息日", "休息日不能误判为午休")

        for mode in MenuBarMode.allCases {
            let stores = [storeAt(8), storeAt(9), storeAt(11, 59), storeAt(12, 30),
                          storeAt(13), scheduleEnd, storeAt(18), storeAt(12, day: 16)]
            stores.forEach { $0.menuBarMode = mode }
            if mode == .punchLedger {
                expect(stores.allSatisfy { $0.menuBarSizingTitles.isEmpty },
                       "账本顶栏应按当前内容定宽，不预留可能出现的差额")
                continue
            }
            let sizingTitles = stores[0].menuBarSizingTitles
            let width = sizingTitles.map { MenuBarTitleLayout($0).displayWidth }.max() ?? 0
            for store in stores {
                expect(store.menuBarSizingTitles == sizingTitles && MenuBarTitleLayout(store.menuBarTitle).displayWidth <= width,
                       "切换真实状态时应复用同一菜单栏宽度，且当前文字应放得下")
            }
        }

        var appearance = midLunch.settings
        appearance.menuBarMode = .countdown
        expect(midLunch.menuBarTitle(for: appearance, incomeBasis: .gross) == "🍱 午休中 · 30 分钟"
               && scheduleEnd.menuBarTitle(for: appearance, incomeBasis: .gross) == "🐂 待打卡"
               && offWork.menuBarTitle(for: appearance, incomeBasis: .gross) == "🏠 已下班",
               "倒计时模式应区分午休、等待打卡和已下班")
        appearance.showEmoji = false
        for mode in [MenuBarMode.today, .month, .hourly] {
            appearance.menuBarMode = mode
            expect(midLunch.menuBarTitle(for: appearance, incomeBasis: .gross) == "午休中"
                   && offWork.menuBarTitle(for: appearance, incomeBasis: .gross) == "已下班",
                   "午休和下班时各金额模式均应只显示状态")
        }

        let session = SettingsSession(store: midLunch, loginStatus: { false }, didApply: {})
        session.draft.lunchEmoji = "☕️"
        session.draft.offWorkEmoji = "🌙"
        session.draft.values.menuBarMode = .iconOnly
        expect(session.apply() && storeAt(12, 30).menuBarTitle == "☕️" && storeAt(18).menuBarTitle == "🌙",
               "仅图标模式应使用已保存的状态专属图标")
        defaults.set(false, forKey: "lunchEnabled")
        expect(storeAt(12, 30).menuBarTitle == "🐂", "未启用午休时应显示常规图标")

        let moyu = storeAt(10)
        var custom = moyu.settings
        custom.menuBarMode = .today
        custom.menuBarEmoji = "⛽️"
        expect(moyu.applySettings(custom) == nil, "应保存自定义菜单栏图标")
        let normalTitle = moyu.menuBarTitle
        moyu.toggleMoyu(at: moyu.now)
        expect(moyu.menuBarTitle == "🐟" + normalTitle.dropFirst(), "摸鱼时只替换图标，金额和布局照常显示")
        expect(AppStore.privacySafeTitle(moyu.menuBarTitle, isPrivate: true).first == "•", "鱼图标应随隐私模式遮挡")
        expect(moyu.menuBarTitle(for: custom, incomeBasis: .gross) == normalTitle, "设置预览应显示所选图标")
        custom.showEmoji = false
        expect(moyu.applySettings(custom) == nil && moyu.menuBarTitle.hasPrefix("¥"), "关闭图标时应继续显示纯金额")
        moyu.menuBarMode = .iconOnly
        expect(moyu.menuBarTitle == "🐟", "仅图标模式应显示鱼图标")
        moyu.toggleMoyu(at: moyu.now)
        expect(moyu.menuBarTitle == "⛽️", "摸鱼结束后应恢复自定义图标")
    }

    private static func verifyPayroll() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        func close(_ first: Double, _ second: Double) -> Bool { abs(first - second) < 0.001 }

        var rules = PayrollSettings()
        rules.enabled = true
        rules.selectCity(.beijing)
        rules[.injury].employerPercent = 0.5
        rules[.maternity].employerPercent = 0.8
        rules.deductions.infantCare = 2000
        rules.deductions.housingRent = 1500
        rules.deductions.seriousIllnessAnnual = 16000
        let may = Payroll.estimate(gross: 20000, settings: rules, year: 2026, month: 5)
        expect(may.payments.count == 6 && may.payments.first { $0.id == .injury }?.employer == 100,
               "五险一金须逐项列出缴费，并区分单位金额")
        expect(close(may.personalTotal, 3103), "工伤及生育保险不应从个人工资中扣除")
        expect(close(may.monthlyTax, 670.86) && close(may.takeHome, 16226.14),
               "跨税档应按累计税额减前期预扣，而非按单月或全年平均税率")
        expect(close(may.projectedAnnualTax, 5956.40), "大病医疗仅进入年度汇算估算")
        let low = Payroll.estimate(gross: 6000, settings: rules, year: 2026, month: 5)
        let high = Payroll.estimate(gross: 60000, settings: rules, year: 2026, month: 5)
        expect(low.payments.first { $0.id == .pension }?.base == 7270
               && high.payments.first { $0.id == .pension }?.base == 36348,
               "城市缴费基数应按险种上下限夹取")

        var custom = PayrollSettings()
        custom.enabled = true
        custom.useHistory = true
        custom.history = WithholdingHistory(year: 2026, month: 4, taxableIncome: 100000, withheld: 5480)
        let actual = Payroll.estimate(gross: 12000, settings: custom, year: 2026, month: 5)
        let advanced = Payroll.estimate(gross: 12000, settings: custom, year: 2026, month: 6)
        let nextYear = Payroll.estimate(gross: 12000, settings: custom, year: 2027, month: 5)
        expect(actual.usedHistory && close(actual.monthlyTax, 700) && close(advanced.monthlyTax, 700),
               "累计历史须按本年记录计算并滚动估算后续月份")
        expect(!nextYear.usedHistory && close(nextYear.monthlyTax, 210), "跨年应重置累计预扣")
        custom.useHistory = false
        custom.upfrontAnnualAllowance = true
        expect(Payroll.estimate(gross: 5500, settings: custom, year: 2026, month: 1).monthlyTax == 0,
               "符合条件时可按全年减除费用预扣")
        custom.upfrontAnnualAllowance = false
        custom[.housing] = ContributionRule(base: 50000, employeePercent: 5, employerPercent: 5)
        custom.housingTaxBaseLimit = 30000
        let housing = Payroll.estimate(gross: 50000, settings: custom, year: 2026, month: 1)
        expect(close(housing.taxableSoFar, 44500) && close(housing.monthlyTax, 1930),
               "超限公积金须减少个人税前扣除，并并入单位超缴部分")

        let suite = "com.niuma.payroll-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(20000.0, forKey: "salary")
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 12, hour: 10))!
        let store = AppStore(defaults: defaults, now: date)
        let session = SettingsSession(store: store, loginStatus: { false }, didApply: {})
        session.draft.payroll.values = rules
        session.draft.payroll[amount: \.deductions.housingLoan] = "1000"
        expect(session.issue == .payroll && !session.apply(), "房租与房贷互斥")
        session.draft.payroll[amount: \.deductions.housingLoan] = "0"
        session.draft.payroll[optionalAmount: \PayrollSettings.[Contribution.pension].minimum] = "坏值"
        expect(!session.apply() && !store.settings.payroll.enabled, "无效缴费基数不能写入正在运行的设置")
        session.draft.payroll[optionalAmount: \PayrollSettings.[Contribution.pension].minimum] = "7270"
        expect(session.apply() && store.effectiveIncomeBasis == .gross, "启用扣缴应保留税前显示偏好")
        let grossTitle = store.menuBarTitle
        session.displayIncomeBasis = .takeHome
        expect(session.hasChanges && store.menuBarTitle == grossTitle && !store.privacyMode,
               "设置里的顶栏选项应在应用前保持为草稿")
        expect(session.apply(), "应用设置应保存金额口径")
        expect(store.setPrivacyPassword("测试密码", confirmation: "测试密码") == nil && store.setPrivacyMode(true) == nil,
               "隐私模式应通过密码入口即时启用")
        expect(store.menuBarTitle != grossTitle && close(store.displayedIncome(20000), may.takeHome),
               "切换到手应使用扣缴测算结果")
        let reopened = AppStore(defaults: defaults, now: date)
        expect(reopened.settings.payroll == store.settings.payroll
               && reopened.effectiveIncomeBasis == .takeHome && reopened.privacyMode,
               "重新打开应保留扣缴参数、显示口径和隐私模式")

        session.draft.values.payday = 15
        store.selectIncomeBasis(.gross)
        expect(store.setPrivacyMode(false, password: "测试密码") == nil, "正确密码应立即关闭隐私模式")
        expect(session.displayIncomeBasis == .gross && !store.privacyMode,
               "设置中的入口应反映右键菜单的即时切换")
        expect(session.apply() && store.effectiveIncomeBasis == .gross && !store.privacyMode,
               "应用其他设置不应覆盖从右键菜单切换的选项")

        session.displayIncomeBasis = .takeHome
        session.revert()
        expect(!session.hasChanges && session.displayIncomeBasis == .gross && !store.privacyMode,
               "撤销修改应恢复当前运行的选项")
    }
}
