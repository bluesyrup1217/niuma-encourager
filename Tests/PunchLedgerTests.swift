import Foundation

@main
struct PunchLedgerTests {
    static func main() {
        testScheduledReminders()
        testHourlyBands()
        testMoyuLunchBreak()
        testManualMoyu()
        testMeetingTimer()
        testEditingClosedPunches()
        testPaidAnnualLeave()
        testBackfillingPunches()
        testCalendarTakeHomeForLegacyPunches()
        let suite = "com.niuma.punch-ledger-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        func near(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.000_001 }

        let store = AppStore(defaults: defaults, now: date(11, 2, 10))
        expect(store.clockIn(at: date(11, 2, 8)) == .salary, "未设置月薪不能打卡")
        var settings = store.settings
        expect(settings.payday == 10, "账本应沿用默认发薪日")
        settings.payday = 1
        settings.monthlySalary = 16_000
        settings.payroll.enabled = true
        expect(store.applySettings(settings) == nil, "应能配置薪资")
        let rate = store.hourlyRate
        let automaticIncome = store.todayEarned
        expect(store.clockIn(at: date(11, 2, 8)) == nil, "应能提前打卡")
        expect(store.clockIn(at: date(11, 2, 9)) == .alreadyClockedIn, "不能重复打上班卡")
        expect(store.todayEarned == automaticIncome, "打卡不能影响原有自动计薪")
        let november = store.punchLedger.active!.period
        expect(november.start == date(11, 1) && november.end == date(12, 1), "默认结算期应覆盖整月")
        expect(store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 8)).gross.earned == 0,
               "确认上班时应从零开始")
        expect(store.remainingTargetWorkDuration(at: date(11, 2, 8)) == 8 * 3600, "刚打卡时应显示完整的设定工时")
        let early = store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 8, 30))
        expect(near(early.gross.earned, 0.5 * rate) && early.workedSeconds == 1800,
               "提前上班也应从打卡起按工时累加")
        expect(store.remainingTargetWorkDuration(at: date(11, 2, 8, 30), dailyTotals: early) == 7.5 * 3600,
               "剩余时长应从设定工时减去已累计的工时")
        let noon = store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 12, 30))
        expect(noon.regularSeconds == 4 * 3600 && noon.extraSeconds == 0, "午休不增加工时")
        expect(store.remainingTargetWorkDuration(at: date(11, 2, 12, 30), dailyTotals: noon) == 4 * 3600
               && store.remainingTargetWorkDuration(at: date(11, 2, 13)) == 4 * 3600,
               "午休期间应暂停工时倒计时")
        let fullDay = store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 17))
        expect(near(fullDay.gross.earned, 8 * rate) && fullDay.extraSeconds == 0, "满八小时时恰好达到日薪")
        expect(store.remainingTargetWorkDuration(at: date(11, 2, 17), dailyTotals: fullDay) == 0,
               "达到设定工时后应显示零")
        let overtime = store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 18))
        expect(near(overtime.gross.earned, 8 * rate) && near(overtime.gross.overtimeCost, rate)
               && overtime.extraSeconds == 3600 && overtime.gross.deduction == 0,
               "第九小时应保持收入封顶并单独记录加班成本")
        expect(store.remainingTargetWorkDuration(at: date(11, 2, 18), dailyTotals: overtime) == 0,
               "加班期间工时倒计时应停在零")
        let sixteenHours = store.punchLedger.totals(for: date(11, 2), through: date(11, 3, 1))
        expect(near(sixteenHours.display(in: .gross).effectiveHourly!, 0)
               && near(sixteenHours.gross.overtimeCost, fullDay.gross.earned),
               "等效时薪应把加班成本计入差额")
        expect(store.punchLedger.confirmedTotals(for: november).workedSeconds == 0, "下班前不可计入周期")

        store.toggleMoyu(at: date(11, 2, 11, 30))
        let moyuLive = store.punchLedger.totals(for: date(11, 2), through: date(11, 2, 11, 45))
        expect(near(moyuLive.gross.referenceAdjustment, rate / 4)
               && near(moyuLive.gross.earned, 3.75 * rate), "摸鱼加成应实时计入参考差额")
        let moyuRestart = AppStore(defaults: defaults, now: date(11, 2, 12, 30))
        expect(moyuRestart.moyuRunning && moyuRestart.punchMoyuShift?.moyuSeconds(through: date(11, 2, 12, 30)) == 1800,
               "摸鱼应跨重启恢复，午休时段不累计")
        moyuRestart.menuBarMode = .punchLedger
        let lunchTotals = moyuRestart.punchLedger.totals(for: date(11, 2), through: moyuRestart.now)
        let grossLunch = lunchTotals.display(in: .gross)
        let takeHomeLunch = lunchTotals.display(in: .takeHome)
        expect(takeHomeLunch.basis == .takeHome && takeHomeLunch.amounts.earned < grossLunch.amounts.earned
               && takeHomeLunch.amounts.moyuCredit < grossLunch.amounts.moyuCredit
               && takeHomeLunch.effectiveHourly! < grossLunch.effectiveHourly!, "切换口径时应同步切换收入、摸鱼加成和时薪")
        for basis in IncomeBasis.allCases {
            moyuRestart.selectIncomeBasis(basis)
            let amounts = lunchTotals.display(in: basis).amounts
            expect(moyuRestart.menuBarTitle == "🐟 " + Fmt.currency(amounts.earned) + " "
                   + Fmt.referenceAmount(amounts.referenceAdjustment)!, "摸鱼计时跨午休时应保留鱼图标和所选金额口径")
        }
        moyuRestart.toggleMoyu(at: date(11, 2, 13, 30))
        let offset = moyuRestart.punchLedger.totals(for: date(11, 2), through: date(11, 2, 18))
        expect(near(offset.gross.moyuCredit, rate) && near(offset.gross.referenceAdjustment, 0),
               "同样长的摸鱼与加班应相互抵消")

        let reopened = AppStore(defaults: defaults, now: date(11, 2, 17))
        expect(reopened.punchLedger.active?.start == date(11, 2, 8), "应跨重启恢复正在计费的打卡")
        settings.monthlySalary *= 2
        settings.payroll.enabled = false
        expect(reopened.applySettings(settings) == nil, "应可更新后续打卡的规则")
        expect(reopened.clockOut(at: date(11, 2, 19)) == nil, "应能打卡下班")
        expect(reopened.clockOut(at: date(11, 2, 19)) == .noOpenShift, "不能重复打下班卡")
        let first = reopened.punchLedger.confirmedTotals(for: november)
        expect(first.normalSeconds == 8 * 3600 && first.workedSeconds == 10 * 3600
               && near(first.gross.overtimeCost, 2 * rate) && near(first.gross.referenceAdjustment, -rate),
               "加班成本与摸鱼加成应单独汇总")
        expect(first.display(in: .takeHome).basis == .takeHome && near(first.gross.earned, 8 * rate),
               "班次应保留打卡时的两种金额和时薪")
        reopened.menuBarMode = .punchLedger
        expect(reopened.menuBarTitle == "🏠 已下班 · " + Fmt.currency(first.gross.earned) + " "
               + Fmt.referenceAmount(first.gross.referenceAdjustment)!, "账本顶栏应同时显示下班状态、锁定金额与差额")
        let later = reopened.punchLedger.totals(for: date(11, 2), through: date(11, 2, 23))
        expect(later.gross.earned == first.gross.earned, "下班后金额应停止")
        expect(near(first.display(in: .gross).effectiveHourly!, 7 * rate / 10),
               "折合时薪须包含摸鱼加成、加班成本及额外工时")

        settings.endMinutes = 17 * 60
        expect(reopened.applySettings(settings) == nil, "应可更新后续班次的下班时间")
        expect(reopened.punchLedger.confirmedTotals(for: november).gross.earned == first.gross.earned,
               "修改排班应保留已结算的日薪")
        expect(reopened.clockIn(at: date(11, 3, 10)) == nil, "次日可再次上班打卡")
        expect(reopened.clockOut(at: date(11, 3, 11)) == nil, "可提前打卡下班")
        expect(reopened.clockIn(at: date(11, 3, 13)) == .dayAlreadyClosed, "确认下班后当天禁止再次上班打卡")
        let partial = reopened.punchLedger.totals(for: date(11, 3), through: date(11, 3, 20))
        let updatedRate = reopened.punchLedger.shifts[1].grossPerSecond * 3600
        expect(partial.regularSeconds == 3600 && partial.extraSeconds == 0, "下班应锁定实际工时")
        expect(partial.normalSeconds == 7 * 3600 && partial.gross.credit == 0
               && near(partial.gross.earned, updatedRate) && near(partial.gross.displayAdjustment, 6 * updatedRate)
               && near(partial.gross.settledIncome, 7 * updatedRate)
               && near(partial.display(in: .gross).effectiveHourly!, 7 * updatedRate),
               "提前下班应把未完成工时补到差额并计入等效时薪")
        let mixed = reopened.punchLedger.confirmedTotals(for: november)
        let mixedDisplay = mixed.display(in: .takeHome)
        expect(mixedDisplay.basis == .gross && near(mixedDisplay.amounts.earned, first.gross.earned + partial.gross.earned),
               "混合口径的周期应按税前汇总")
        expect(near(mixedDisplay.amounts.settledIncome, 8 * rate + 7 * updatedRate)
               && near(mixedDisplay.effectiveHourly!, (7 * rate + 7 * updatedRate) / 11),
               "周期结算收入应含补足，等效时薪还须含加班与摸鱼差额")

        expect(reopened.clockIn(at: date(11, 4, 13, 30)) == nil, "午休后可打卡")
        let liveLate = reopened.punchLedger.totals(for: date(11, 4), through: date(11, 4, 14))
        expect(liveLate.workedSeconds == 1800 && near(liveLate.gross.earned, 0.5 * updatedRate), "午休后打卡从零累加")
        expect(reopened.clockOut(at: date(11, 4, 17)) == nil, "应能正常下班")
        let late = reopened.punchLedger.totals(for: date(11, 4), through: date(11, 4, 18))
        expect(near(late.gross.earned, 3.5 * updatedRate) && near(late.gross.settledIncome, 7 * updatedRate)
               && near(late.display(in: .gross).effectiveHourly!, 2 * updatedRate),
               "提前结算时的等效时薪须计入补足")

        expect(reopened.clockIn(at: date(11, 5, 18)) == nil && reopened.clockOut(at: date(11, 5, 19)) == nil,
               "班后也可打卡")
        let afterWork = reopened.punchLedger.totals(for: date(11, 5), through: date(11, 5, 20))
        expect(afterWork.extraSeconds == 0 && near(afterWork.gross.earned, updatedRate),
               "加班以累计工时为准，不受排班下班时刻影响")

        expect(reopened.clockIn(at: date(11, 6, 10)) == nil && reopened.clockOut(at: date(11, 6, 18)) == nil,
               "可记录错开一小时的工作时段")
        let shifted = reopened.punchLedger.totals(for: date(11, 6), through: date(11, 6, 19))
        expect(near(shifted.gross.earned, 7 * updatedRate) && shifted.gross.deduction == 0 && shifted.gross.credit == 0,
               "实际工时与正常工时相同时，仅记正常日薪")

        expect(reopened.clockIn(at: date(11, 7, 10)) == nil && reopened.clockOut(at: date(11, 7, 11)) == nil,
               "休息日应可打卡")
        let weekend = reopened.punchLedger.totals(for: date(11, 7), through: date(11, 7, 12))
        expect(weekend.regularSeconds == 3600 && weekend.extraSeconds == 0 && near(weekend.gross.earned, updatedRate),
               "休息日主动打卡也按正常工时标准累计")

        expect(reopened.clockIn(at: date(11, 30, 16)) == nil, "结算前可打卡")
        settings.payday = 15
        expect(reopened.applySettings(settings) == nil, "可修改发薪日")
        let december = reopened.payCycle(containing: date(11, 30, 20))
        expect(december.start == date(11, 15) && december.end == date(12, 15),
               "修改发薪日后，账本应采用新的发薪周期")
        reopened.toggleMoyu(at: date(11, 30, 23, 30))
        reopened.refresh(at: date(11, 30, 23, 59))
        expect(reopened.punchLedger.active != nil, "零点前不应自动结算")
        reopened.refresh(at: date(12, 1))
        let overnight = reopened.punchLedger.shifts.last!
        let overnightTotals = reopened.punchLedger.totals(for: overnight.day, through: date(12, 1, 2))
        expect(overnight.period == november && overnight.day == date(11, 30)
               && overnight.end == date(12, 1) && overnight.settlement == .midnight
               && overnightTotals.regularSeconds == 7 * 3600 && overnightTotals.extraSeconds == 3600,
               "零点应自动结算在上班日和原周期")
        expect(near(overnightTotals.gross.overtimeCost, updatedRate)
               && near(overnightTotals.gross.moyuCredit, 0.5 * updatedRate) && !reopened.moyuRunning
               && reopened.punchLedger.displayDay(at: date(12, 1)) == date(12, 1),
               "零点应锁定摸鱼与加班差额，次日显示新一天")
        expect(reopened.payCycle(containing: date(12, 1)) == december
               && reopened.punchLedger.confirmedTotals(for: december).workedSeconds == overnightTotals.workedSeconds,
               "发薪周期应跨自然月，并按上班日归入已有记录")

        let start = date(12, 2, 9)
        let nextDay = date(12, 3, 10)
        expect(reopened.clockIn(at: start) == nil, "应能开始待自动结算的打卡")
        expect(reopened.closePunchShift(at: start, now: date(12, 2, 10)) == .invalidTime, "不能结算零时长")
        let restored = AppStore(defaults: defaults, now: nextDay)
        expect(restored.payday == 15 && restored.punchLedger.active == nil
               && restored.punchLedger.shifts.last?.end == date(12, 3)
               && restored.punchLedger.shifts.last?.settlement == .midnight
               && restored.punchLedger.confirmedTotals(for: december).regularSeconds == 14 * 3600,
               "次日重启应按原上班日零点补结，保留原结算周期")
        expect(restored.displayState == .status(.working), "昨日零点结算不能把次日显示为已下班")
        expect(restored.clockIn(at: date(12, 3, 10)) == nil && restored.discardOpenPunchShift() == nil,
               "应能作废未结束的打卡")
        expect(restored.punchLedger.shifts.count == reopened.punchLedger.shifts.count, "作废只能移除当前记录")

        expect(restored.clockIn(at: date(12, 3, 10)) == nil, "可再次打卡")
        var legacyLedger = restored.punchLedger
        var previousHourlyLedger = legacyLedger
        previousHourlyLedger.shifts[0].tracksOvertimeCost = nil
        previousHourlyLedger.shifts[previousHourlyLedger.shifts.count - 1].tracksOvertimeCost = nil
        defaults.set(try! JSONEncoder().encode(previousHourlyLedger), forKey: "punchLedgerV1")
        let hourlyUpgrade = AppStore(defaults: defaults, now: date(12, 3, 11)).punchLedger
        let previouslyClosed = hourlyUpgrade.totals(for: date(11, 2), through: date(11, 2, 23))
        expect(hourlyUpgrade.active?.tracksOvertimeCost == true && near(previouslyClosed.gross.earned, 6 * rate)
               && previouslyClosed.gross.overtimeCost == 0, "进行中的按小时打卡应切换新规则，已结算金额应保留")
        let closedLate = legacyLedger.shifts.firstIndex { $0.day == date(11, 4) }!
        legacyLedger.shifts[closedLate].normalSeconds = nil
        legacyLedger.shifts[closedLate].accruesByHour = nil
        legacyLedger.shifts[closedLate].tracksOvertimeCost = nil
        legacyLedger.shifts[legacyLedger.shifts.count - 1].normalSeconds = nil
        legacyLedger.shifts[legacyLedger.shifts.count - 1].accruesByHour = nil
        legacyLedger.shifts[legacyLedger.shifts.count - 1].tracksOvertimeCost = nil
        let currentDay = legacyLedger.shifts.firstIndex { $0.day == date(12, 2) }!
        let firstShortPunch = PunchShift(start: date(12, 2, 10), end: date(12, 2, 10, 2), day: date(12, 2),
                                         period: december,
                                         scheduled: DateInterval(start: date(12, 2, 9), end: date(12, 2, 17, 30)),
                                         lunch: DateInterval(start: date(12, 2, 12), end: date(12, 2, 13)),
                                         grossPerSecond: 100 / 3600, takeHomePerSecond: 90.4 / 3600)
        let secondStart = date(12, 2, 14)
        let secondShortPunch = PunchShift(start: secondStart, end: secondStart.addingTimeInterval(144),
                                          day: date(12, 2), period: december, scheduled: firstShortPunch.scheduled,
                                          lunch: DateInterval(start: secondStart, duration: 3600),
                                          grossPerSecond: 110 / 3600, takeHomePerSecond: nil)
        legacyLedger.shifts.replaceSubrange(currentDay...currentDay, with: [firstShortPunch, secondShortPunch])
        defaults.set(try! JSONEncoder().encode(legacyLedger), forKey: "punchLedgerV1")
        let upgraded = AppStore(defaults: defaults, now: date(12, 3, 11))
        expect(upgraded.punchLedger.active?.normalSeconds == 7 * 3600
               && upgraded.punchLedger.shifts[closedLate].normalSeconds == nil,
               "升级应为进行中打卡补齐日薪基准，并保留已结算周期的历史金额")
        let migrated = upgraded.punchLedger.totals(for: date(12, 2), through: date(12, 3, 11))
        let migratedDisplay = migrated.display(in: .takeHome)
        expect(migrated.workedSeconds == 264 && migrated.normalSeconds == 7.5 * 3600
               && migratedDisplay.basis == .takeHome && near(migratedDisplay.amounts.base, 678)
               && near(migratedDisplay.amounts.credit, (7.5 - 264.0 / 3600) * 90.4),
               "本期旧记录须按当天首次打卡的基准补计一次日薪和早退差额")
        expect(upgraded.punchLedger.shifts[currentDay + 1].start == secondShortPunch.start
               && upgraded.punchLedger.shifts[currentDay + 1].end == secondShortPunch.end,
               "升级须保留原始打卡时间")
        let afterSettlement = AppStore(defaults: defaults, now: date(12, 16))
        let settled = afterSettlement.punchLedger.totals(for: date(12, 2), through: date(12, 16)).display(in: .takeHome)
        expect(near(settled.amounts.earned, migratedDisplay.amounts.earned),
               "升级后的金额须持久化，跨周期重启后继续保留")

        let clearSuite = suite + ".clear"
        let clearDefaults = UserDefaults(suiteName: clearSuite)!
        defer { clearDefaults.removePersistentDomain(forName: clearSuite) }
        let clearStore = AppStore(defaults: clearDefaults, now: date(12, 1, 11))
        var clearSettings = clearStore.settings
        clearSettings.monthlySalary = 16_000
        clearSettings.payday = 1
        expect(clearStore.applySettings(clearSettings) == nil, "应能设置测试月薪")
        expect(clearStore.clockIn(at: date(11, 30, 9)) == nil && clearStore.clockOut(at: date(11, 30, 18)) == nil,
               "应保留上一期的打卡")
        let today = date(12, 1)
        expect(clearStore.clockIn(at: date(12, 1, 9)) == nil && clearStore.clockOut(at: date(12, 1, 10)) == nil,
               "应能结算今天的记录")
        let lockedPeriod = clearStore.punchLedger.shifts.last!.period
        clearSettings.payday = 15
        expect(clearStore.applySettings(clearSettings) == nil, "可设置新的发薪日")
        let newCycle = clearStore.payCycle(containing: today)
        expect(clearStore.clearTodayPunches(for: today, now: date(12, 2)) == .dayChanged,
               "跨午夜后不能执行先前确认的清除操作")
        expect(clearStore.setPrivacyPassword("测试密码", confirmation: "测试密码") == nil
               && clearStore.setPrivacyMode(true) == nil
               && clearStore.clearTodayPunches(for: today, now: date(12, 1, 11)) == .privacyLocked,
               "隐私锁定时禁止清除账本")
        expect(clearStore.setPrivacyMode(false, password: "测试密码") == nil, "可解锁账本")
        expect(clearStore.clearTodayPunches(for: today, now: date(12, 1, 11)) == nil,
               "应能清除已结算的今日记录")

        let cleared = AppStore(defaults: clearDefaults, now: date(12, 1, 11))
        expect(!cleared.punchLedger.hasPunches(on: today) && !cleared.punchLedger.isDayClosed(today)
               && cleared.punchLedger.shifts.count == 1 && cleared.punchLedger.shifts[0].day == date(11, 30),
               "清除仅移除今天的记录，重启后保留其他日期")
        expect(cleared.punchLedger.confirmedTotals(for: lockedPeriod).workedSeconds == 0,
               "清除后本期不再计入当天工时")
        expect(cleared.clearTodayPunches(for: today, now: date(12, 1, 11)) == .noPunchesToday,
               "清除后的空账本应拒绝重复清除")
        expect(cleared.clockIn(at: date(12, 1, 11)) == nil && cleared.punchLedger.active?.period == newCycle,
               "同日可重新打卡，并使用统一后的发薪周期")
        expect(cleared.clearTodayPunches(for: today, now: date(12, 1, 12)) == nil && cleared.punchLedger.active == nil,
               "清除进行中的记录应停止计费")

        let originalStart = date(12, 1, 11, 30)
        let editAt = date(12, 1, 12)
        expect(cleared.clockIn(at: originalStart) == nil, "应能开始待修改的打卡")
        cleared.toggleMoyu(at: date(12, 1, 11, 35))
        cleared.toggleMoyu(at: date(12, 1, 11, 45))
        expect(cleared.editPunchStart(date(11, 30, 23), from: originalStart, now: editAt) == .invalidStartTime
               && cleared.editPunchStart(date(12, 1, 12, 1), from: originalStart, now: editAt) == .invalidStartTime,
               "修改上班时间应拒绝跨日和未来时间")
        let editedStart = date(12, 1, 11, 40)
        expect(cleared.editPunchStart(editedStart, from: originalStart, now: editAt) == nil,
               "应能修改当班的上班时间")
        let edited = AppStore(defaults: clearDefaults, now: editAt)
        let editedTotals = edited.punchLedger.totals(for: today, through: editAt)
        let editedRate = edited.punchLedger.active!.grossPerSecond
        expect(edited.punchLedger.active?.start == editedStart && edited.punchLedger.active?.period == newCycle
               && editedTotals.workedSeconds == 20 * 60 && near(editedTotals.gross.earned, 20 * 60 * editedRate)
               && near(editedTotals.gross.moyuCredit, 5 * 60 * editedRate),
               "重启后应保留修改并按新起点重算收入和与当班重叠的摸鱼时间")
        var newSchedule = edited.settings
        newSchedule.endMinutes = 17 * 60
        expect(edited.applySettings(newSchedule) == nil, "应可保存当班的新下班时间")
        let shiftedRate = editedRate * 8 / 7
        let rescheduled = edited.punchLedger.totals(for: today, through: editAt)
        expect(rescheduled.workedSeconds == editedTotals.workedSeconds && rescheduled.normalSeconds == 7 * 3600
               && near(rescheduled.gross.earned, 20 * 60 * shiftedRate)
               && near(rescheduled.gross.moyuCredit, 5 * 60 * shiftedRate),
               "修改下班时间应立即换算当班收入和摸鱼金额")
        expect(edited.remainingTargetWorkDuration(at: editAt, dailyTotals: rescheduled) == 7 * 3600 - 20 * 60,
               "修改作息后应按新的每日工时倒计时")
        let rescheduledOvertime = edited.punchLedger.totals(for: today, through: date(12, 1, 20))
        expect(near(rescheduledOvertime.gross.earned, 8 * 3600 * editedRate)
               && near(rescheduledOvertime.gross.overtimeCost, 20 * 60 * shiftedRate),
               "改班后的加班应使用新门槛，收入封顶值仍是原日薪")

        clearDefaults.set(16 * 60, forKey: "end")
        let recovered = AppStore(defaults: clearDefaults, now: editAt)
        let recoveredTotals = recovered.punchLedger.totals(for: today, through: editAt)
        expect(recoveredTotals.normalSeconds == 6 * 3600
               && near(recoveredTotals.gross.earned, 20 * 60 * editedRate * 8 / 6),
               "启动时应补齐旧版已经保存的排班改动")
        expect(recovered.closePunchShift(at: date(12, 1, 11, 50), now: editAt) == nil,
               "当班也应支持手动保存实际下班时间")
        let corrected = recovered.punchLedger.confirmedTotals(for: lockedPeriod)
        expect(corrected.workedSeconds == 10 * 60 && near(corrected.gross.earned, 10 * 60 * editedRate * 8 / 6),
               "补签后的收入应以手动选择的实际下班时间为准")
        let overtimeStart = date(12, 1, 14)
        let overtimeRate = recovered.punchLedger.shifts.last!.grossPerSecond
        expect(recovered.clockIn(at: overtimeStart) == .dayAlreadyClosed
               && recovered.resumePunchOvertime(at: overtimeStart) == nil
               && recovered.resumePunchOvertime(at: overtimeStart) == .alreadyClockedIn,
               "今日结算后须通过继续加班开启新时段，且不能重复开始")
        recovered.toggleMoyu(at: date(12, 1, 14, 5))
        let resumed = AppStore(defaults: clearDefaults, now: date(12, 1, 14, 15))
        expect(resumed.punchLedger.active?.overtimeContinuation == true && resumed.moyuRunning,
               "加班与摸鱼应跨重启恢复")
        resumed.toggleMoyu(at: date(12, 1, 14, 15))
        expect(resumed.clockOut(at: date(12, 1, 15)) == nil, "继续加班应可再次结算")
        let combined = resumed.punchLedger.totals(for: today, through: date(12, 1, 15))
        expect(combined.workedSeconds == 70 * 60 && combined.extraSeconds == 3600 && combined.moyuSeconds == 15 * 60
               && near(combined.gross.settledIncome, corrected.gross.settledIncome)
               && near(combined.gross.settlementCredit, corrected.gross.settlementCredit)
               && near(combined.gross.overtimeCost, 3600 * overtimeRate)
               && near(combined.display(in: .gross).effectiveHourly!,
                       (corrected.gross.settledIncome - 45 * 60 * overtimeRate) * 3600 / (70 * 60)),
               "继续加班应保留原收入和补足，仅追加实到工时、加班成本及摸鱼加成")
        expect(resumed.resumePunchOvertime(at: date(12, 1, 23, 30)) == nil, "同日可以再次继续加班")
        resumed.refresh(at: date(12, 2, 8))
        let midnightOvertime = resumed.punchLedger.shifts.last!
        expect(midnightOvertime.end == date(12, 2) && midnightOvertime.settlement == .midnight
               && resumed.resumePunchOvertime(at: date(12, 2, 8)) == .noSettledPunchToday
               && resumed.clockIn(at: date(12, 2, 8)) == nil,
               "续班须在零点自动结束，并允许次日重新上班")
        print("打卡计费与结算测试通过")
    }

    private static func testCalendarTakeHomeForLegacyPunches() {
        let suite = "com.niuma.legacy-punch-estimates." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(16_000.0, forKey: "salary")
        let calendar = Calendar.current
        func date(_ month: Int, _ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
        }

        let store = AppStore(defaults: defaults, now: date(3, 30, 9))
        for (month, day) in [(3, 30), (4, 1)] {
            precondition(store.clockIn(at: date(month, day, 9)) == nil)
            precondition(store.clockOut(at: date(month, day, 18)) == nil)
        }
        let original = store.punchLedger.shifts
        precondition(original.allSatisfy { $0.takeHomePerSecond == nil })
        precondition(store.punchShiftsWithEstimatedTakeHome(original).estimatedStarts.isEmpty)

        var settings = store.settings
        settings.payroll.enabled = true
        precondition(store.applySettings(settings) == nil)
        precondition(store.clockIn(at: date(4, 2, 9)) == nil && store.clockOut(at: date(4, 2, 18)) == nil)
        let reopened = AppStore(defaults: defaults, now: date(4, 3, 10))
        let source = reopened.punchLedger.shifts
        let savedLedger = defaults.data(forKey: "punchLedgerV1")
        let estimate = reopened.punchShiftsWithEstimatedTakeHome(source)
        precondition(estimate.estimatedStarts == Set(original.map(\.start)))
        for (index, month) in [3, 4].enumerated() {
            let ratio = Payroll.estimate(gross: settings.monthlySalary, settings: settings.payroll,
                                         year: 2026, month: month).takeHome / settings.monthlySalary
            precondition(estimate.shifts[index].takeHomePerSecond == source[index].grossPerSecond * ratio)
        }
        precondition(estimate.shifts[2].takeHomePerSecond == source[2].takeHomePerSecond)
        let cutoff = date(4, 3, 10)
        let originalTotals = PunchLedger.totals(source, through: cutoff)
        let totals = PunchLedger.totals(estimate.shifts, through: cutoff)
        precondition(originalTotals.takeHome == nil && totals.takeHome != nil)
        precondition(totals.gross.settledIncome == originalTotals.gross.settledIncome)
        let legacyDay = PunchLedger.totals([estimate.shifts[0]], through: cutoff)
        reopened.selectIncomeBasis(.takeHome)
        precondition(legacyDay.display(in: reopened.effectiveIncomeBasis).basis == .takeHome)
        precondition(legacyDay.display(in: .takeHome).amounts.settledIncome < legacyDay.gross.settledIncome)
        precondition(reopened.punchLedger.shifts[0].takeHomePerSecond == nil && defaults.data(forKey: "punchLedgerV1") == savedLedger)
    }

    private static func testBackfillingPunches() {
        let suite = "com.niuma.punch-backfill." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(16_000.0, forKey: "salary")
        let calendar = Calendar.current
        func date(_ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
        }

        let now = date(16, 10)
        let store = AppStore(defaults: defaults, now: now)
        var settings = store.settings
        settings.payroll.enabled = true
        precondition(store.applySettings(settings) == nil)
        precondition(store.clockIn(at: date(12, 9)) == nil && store.clockOut(at: date(12, 19)) == nil)
        precondition(store.clockIn(at: date(16, 9)) == nil)
        let active = store.punchLedger.active?.start

        precondition(store.backfillPunch(on: date(13), start: date(13, 17), end: date(13, 9), now: now) == .closedPunchEndBeforeStart)
        precondition(store.backfillPunch(on: date(15), start: date(15, 11), end: date(16, 10), now: now) == .punchOverlap)
        precondition(store.backfillPunch(on: date(17), start: date(17, 9), end: date(17, 18), now: now) == .closedPunchEndInFuture)
        precondition(store.backfillPunch(on: date(13), start: date(13, 9), end: date(13, 19), now: now) == nil)
        precondition(store.backfillPunch(on: date(13), start: date(13, 9), end: date(13, 19), now: now) == .backfillDayHasPunches)
        precondition(store.backfillPunch(on: date(15), start: date(15, 21), end: date(16, 1), now: now) == nil)
        precondition(store.punchLedger.active?.start == active)

        let reopened = AppStore(defaults: defaults, now: now)
        let ledger = reopened.punchLedger
        precondition(ledger.shifts.map(\.day) == [date(12), date(13), date(15), date(16)])
        precondition(ledger.shifts[0].isBackfilled == nil && ledger.shifts[1].isBackfilled == true
                     && ledger.shifts[2].isBackfilled == true && ledger.active?.start == active)
        let regular = ledger.totals(for: date(12), through: now)
        let backfill = ledger.totals(for: date(13), through: now)
        precondition(backfill.workedSeconds == 9 * 3600 && backfill.extraSeconds == 3600)
        precondition(backfill.gross.settledIncome == regular.gross.settledIncome
                     && backfill.takeHome?.settledIncome == regular.takeHome?.settledIncome
                     && backfill.display(in: .takeHome).effectiveHourly == regular.display(in: .takeHome).effectiveHourly)
        precondition(ledger.confirmedTotals(for: reopened.payCycle(containing: now)).workedSeconds == 22 * 3600)
        let shift = ledger.shifts[1]
        precondition(reopened.editClosedPunch(shift, start: date(13, 10), end: date(13, 18), now: now) == nil
                     && reopened.punchLedger.shifts[1].isBackfilled == true)
        let edited = reopened.punchLedger.shifts[1]
        precondition(reopened.cancelBackfill(shift) == .closedPunchChanged)
        precondition(reopened.cancelBackfill(ledger.shifts[0]) == .closedPunchChanged)
        let password = "test-password"
        precondition(reopened.setPrivacyPassword(password, confirmation: password) == nil)
        precondition(reopened.setPrivacyMode(true) == nil && reopened.cancelBackfill(edited) == .privacyLocked)
        precondition(reopened.setPrivacyMode(false, password: password) == nil)
        precondition(reopened.cancelBackfill(edited) == nil)
        let afterCancellation = AppStore(defaults: defaults, now: now)
        let remaining = afterCancellation.punchLedger
        precondition(remaining.shifts.map(\.day) == [date(12), date(15), date(16)] && remaining.active?.start == active)
        precondition(!remaining.hasPunches(on: date(13)) && remaining.totals(for: date(13), through: now).gross.settledIncome == 0)
        precondition(remaining.confirmedTotals(for: afterCancellation.payCycle(containing: now)).workedSeconds == 13 * 3600)
        precondition(afterCancellation.backfillPunch(on: date(13), start: date(13, 9), end: date(13, 19), now: now) == nil)
    }

    private static func testPaidAnnualLeave() {
        let suite = "com.niuma.paid-annual-leave." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(18_000.0, forKey: "salary")
        let calendar = Calendar.current
        func date(_ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-8 }

        let store = AppStore(defaults: defaults, now: date(12, 9))
        var settings = store.settings
        settings.payroll.enabled = true
        precondition(store.applySettings(settings) == nil)
        store.selectIncomeBasis(.takeHome)
        precondition(store.clockIn(at: date(12, 9)) == nil && store.clockOut(at: date(12, 18)) == nil)
        let period = store.payCycle(containing: date(13))
        let worked = store.punchLedger.confirmedTotals(for: period, through: date(12, 18))
        let dayRate = store.dayRate

        precondition(store.setPaidAnnualLeave(on: date(12), enabled: true) == .backfillDayHasPunches)
        precondition(store.setPaidAnnualLeave(on: date(14), enabled: true) == .annualLeaveNeedsWorkday)
        precondition(store.setPaidAnnualLeave(on: date(13), enabled: true) == nil)
        precondition(store.setPaidAnnualLeave(on: date(13), enabled: true) == nil)
        precondition(store.punchLedger.shifts.count == 1 && store.punchLedger.annualLeaves?.count == 1)
        precondition(store.punchLedger.confirmedTotals(for: period, through: date(12, 18)).paidLeaveDays == 0)
        precondition(!store.nextWorkdayText.contains("明天"))

        let reopened = AppStore(defaults: defaults, now: date(13, 10))
        let leave = reopened.punchLedger.totals(for: date(13), through: reopened.now)
        let cycle = reopened.punchLedger.confirmedTotals(for: period, through: reopened.now)
        precondition(reopened.status == .annualLeave && reopened.workedSecondsToday == 0)
        precondition(reopened.workdaysThisMonth == store.workdaysThisMonth && near(reopened.todayEarned, dayRate))
        precondition(reopened.scheduledPunchReminder(at: reopened.now) == nil)
        precondition(reopened.clockIn(at: reopened.now) == .paidAnnualLeave)
        precondition(reopened.backfillPunch(on: date(13), start: date(13, 8), end: date(13, 9), now: reopened.now) == .paidAnnualLeave)
        let shift = reopened.punchLedger.shifts[0]
        precondition(reopened.editClosedPunch(shift, start: shift.start, end: date(13, 1), now: reopened.now) == .paidAnnualLeave)
        precondition(leave.hasPaidActivity && leave.workedSeconds == 0 && leave.extraSeconds == 0 && leave.moyuSeconds == 0)
        precondition(leave.display(in: .takeHome).basis == .takeHome && leave.display(in: .takeHome).effectiveHourly == nil)
        precondition(near(leave.gross.settledIncome, dayRate) && near(leave.takeHome!.settledIncome, worked.takeHome!.settledIncome))
        precondition(cycle.paidLeaveDays == 1 && cycle.workedSeconds == worked.workedSeconds)
        precondition(near(cycle.gross.settledIncome, worked.gross.settledIncome + dayRate))
        precondition(near(cycle.display(in: .takeHome).effectiveHourly!, worked.display(in: .takeHome).effectiveHourly!))
        precondition(near(reopened.displayedPayCycleEarned, leave.takeHome!.settledIncome * 4))

        precondition(reopened.setPaidAnnualLeave(on: date(13), enabled: false) == nil)
        precondition(reopened.status == .working && reopened.punchLedger.annualLeaves == nil)
        precondition(reopened.punchLedger.confirmedTotals(for: period, through: reopened.now).paidLeaveDays == 0)
        precondition(reopened.clockIn(at: reopened.now) == nil)
    }

    private static func testEditingClosedPunches() {
        let suite = "com.niuma.closed-punch-edit-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(16_000.0, forKey: "salary")

        func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
        }

        let store = AppStore(defaults: defaults, now: date(9, 9))
        precondition(store.clockIn(at: date(9, 9)) == nil)
        store.toggleMoyu(at: date(9, 10))
        store.toggleMoyu(at: date(9, 11))
        precondition(store.clockOut(at: date(9, 18)) == nil)
        precondition(store.resumePunchOvertime(at: date(9, 20)) == nil)
        store.refresh(at: date(10))
        precondition(store.clockIn(at: date(10, 9)) == nil)

        let original = store.punchLedger.shifts[0]
        let continued = store.punchLedger.shifts[1]
        let now = date(10, 10)
        let originalPeriod = store.payCycle(containing: original.day)
        let before = store.punchLedger.confirmedTotals(for: originalPeriod)
        let newStart = date(9, 10, 30)
        let newEnd = date(9, 19)
        precondition(store.editClosedPunch(original, start: date(8, 23), end: newEnd, now: now) == .closedPunchStartDay)
        precondition(store.editClosedPunch(original, start: newStart, end: newStart, now: now) == .closedPunchEndBeforeStart)
        precondition(store.editClosedPunch(original, start: original.start, end: date(10, 9, 30), now: now) == .closedPunchTooLong)
        precondition(store.editClosedPunch(original, start: newStart, end: date(9, 21), now: now) == .punchOverlap)
        precondition(store.editClosedPunch(continued, start: date(9, 17), end: date(9, 23), now: now) == .punchOverlap)
        precondition(store.editClosedPunch(continued, start: continued.start, end: date(10, 10, 30), now: now) == .closedPunchEndInFuture)
        precondition(store.editClosedPunch(continued, start: continued.start, end: date(10, 9, 30), now: now) == .punchOverlap)

        let password = "test-password"
        precondition(store.setPrivacyPassword(password, confirmation: password) == nil && store.setPrivacyMode(true) == nil)
        precondition(store.editClosedPunch(original, start: newStart, end: newEnd, now: now) == .privacyLocked)
        precondition(store.setPrivacyMode(false, password: password) == nil)
        precondition(store.editClosedPunch(original, start: newStart, end: newEnd, now: now) == nil)
        precondition(store.editClosedPunch(original, start: newStart, end: newEnd, now: now) == .closedPunchChanged)
        precondition(store.editClosedPunch(continued, start: date(9, 19), end: date(10, 1), now: now) == nil)

        let restored = AppStore(defaults: defaults, now: now)
        let revised = restored.punchLedger.shifts[0]
        let revisedOvertime = restored.punchLedger.shifts[1]
        precondition(revised.start == newStart && revised.end == newEnd && revised.period == original.period
                     && revised.grossPerSecond == original.grossPerSecond && revised.lunch == original.lunch)
        precondition(revisedOvertime.day == original.day && revisedOvertime.end == date(10, 1)
                     && revisedOvertime.settlement == .manual && revisedOvertime.overtimeContinuation == true)
        precondition(restored.punchLedger.active?.start == date(10, 9))
        let after = restored.punchLedger.confirmedTotals(for: originalPeriod)
        precondition(after.workedSeconds == 13.5 * 3600 && after.moyuSeconds == 1800
                     && after.gross.overtimeCost > before.gross.overtimeCost
                     && after.display(in: .gross).effectiveHourly != before.display(in: .gross).effectiveHourly,
                     "保存后应按修正后的上下班时间、原计费规则和原发薪周期重新汇总")
    }

    private static func testMoyuLunchBreak() {
        let calendar = Calendar.current
        let morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        let lunchStart = morning.addingTimeInterval(3 * 3600)
        let lunchEnd = lunchStart.addingTimeInterval(3600)
        let beforeLunch = lunchStart.addingTimeInterval(-1)

        for hasPunch in [false, true] {
            let suite = "com.niuma.moyu-lunch-tests." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(16_000.0, forKey: "salary")
            let store = AppStore(defaults: defaults, now: beforeLunch)
            if hasPunch { precondition(store.clockIn(at: morning) == nil) }

            precondition(store.canToggleMoyu, "午休前应能开始摸鱼")
            store.toggleMoyu(at: lunchStart)
            precondition(!store.moyuRunning, "点击发生在午休起点时应拒绝开始，即使界面尚未刷新")

            store.toggleMoyu(at: beforeLunch)
            precondition(store.moyuRunning)
            let counted = store.moyuSeconds
            store.refresh(at: lunchStart)
            precondition(!store.canToggleMoyu && store.moyuSeconds == counted, "午休时应锁定按钮并暂停计时")
            store.toggleMoyu(at: lunchStart)
            precondition(store.moyuRunning, "午休时应保留正在进行的摸鱼会话")

            store.refresh(at: lunchEnd)
            precondition(store.canToggleMoyu && store.moyuSeconds == counted + 1, "午休结束应立即恢复按钮和计时")
            store.toggleMoyu(at: lunchEnd)
            precondition(!store.moyuRunning, "午休结束后应能结束摸鱼")
        }
    }

    private static func testManualMoyu() {
        let suite = "com.niuma.manual-moyu." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(16_000.0, forKey: "salary")
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        let day = calendar.startOfDay(for: start)
        func after(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes) * 60) }

        let store = AppStore(defaults: defaults, now: start)
        var settings = store.settings
        settings.payroll.enabled = true
        precondition(store.applySettings(settings) == nil)
        precondition(store.clockIn(at: start) == nil)
        precondition(store.addManualMoyu(minutes: 0, for: day, at: after(10)) == .invalidMoyuMinutes)
        precondition(store.addManualMoyu(minutes: 11, for: day, at: after(10)) == .moyuExceedsWorkedTime)
        precondition(store.addManualMoyu(minutes: 5, for: day, at: after(10)) == nil && !store.moyuRunning)
        store.toggleMoyu(at: after(12))
        precondition(store.addManualMoyu(minutes: 2, for: day, at: after(15)) == nil && store.moyuRunning)
        store.toggleMoyu(at: after(16))

        let reopened = AppStore(defaults: defaults, now: after(20))
        let totals = reopened.punchLedger.totals(for: day, through: reopened.now)
        let shift = reopened.punchLedger.active!
        precondition(shift.manualMoyuSeconds == 7 * 60 && totals.moyuSeconds == 11 * 60)
        precondition(totals.workedSeconds == 20 * 60 && totals.gross.moyuCredit == 11 * 60 * shift.grossPerSecond)
        precondition(totals.takeHome?.moyuCredit == 11 * 60 * shift.takeHomePerSecond!)
        precondition(reopened.manualMoyuMinuteLimit(at: after(185)) == reopened.manualMoyuMinuteLimit(at: after(180)))
        precondition(reopened.clockOut(at: after(20)) == nil && !reopened.canToggleMoyu)
        precondition(reopened.addManualMoyu(minutes: 8, for: day, at: after(140)) == nil)
        precondition(reopened.manualMoyuMinuteLimit(at: after(140)) == 1)
        precondition(reopened.resumePunchOvertime(at: after(365)) == nil)
        precondition(reopened.punchLedger.active?.manualMoyuSeconds == nil)
        precondition(reopened.addManualMoyu(minutes: 3, for: day, at: after(367)) == nil)
        precondition(reopened.punchLedger.active?.manualMoyuSeconds == 120)
        precondition(reopened.punchLedger.totals(for: day, through: after(367)).moyuSeconds == 22 * 60)
        precondition(reopened.addManualMoyu(minutes: 1, for: day, at: after(24 * 60)) == .dayChanged)

        let scheduledDay = calendar.date(byAdding: .day, value: 2, to: day)!
        let scheduledTime = calendar.date(byAdding: .hour, value: 10, to: scheduledDay)!
        let scheduled = AppStore(defaults: defaults, now: scheduledTime)
        precondition(scheduled.punchLedger.active == nil)
        precondition(scheduled.addManualMoyu(minutes: 15, for: scheduledDay, at: scheduledTime) == nil)
        let reloaded = AppStore(defaults: defaults, now: scheduledTime)
        precondition(reloaded.moyuSeconds == 900 && reloaded.manualMoyuMinuteLimit(at: scheduledTime) == 45)
        precondition(reloaded.setPrivacyPassword("passcode", confirmation: "passcode") == nil)
        precondition(reloaded.setPrivacyMode(true) == nil)
        precondition(reloaded.addManualMoyu(minutes: 1, for: scheduledDay, at: scheduledTime) == .privacyLocked)
    }

    private static func testMeetingTimer() {
        let suite = "com.niuma.meeting-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 10))!
        let store = AppStore(defaults: defaults, now: start)
        var settings = store.settings
        settings.monthlySalary = 16_000
        settings.payroll.enabled = true
        precondition(store.applySettings(settings) == nil)
        precondition(store.clockIn(at: start) == nil)

        let firstEnd = start.addingTimeInterval(600)
        store.refresh(at: firstEnd)
        let automaticIncome = store.todayEarned
        let ledger = store.punchLedger.totals(for: calendar.startOfDay(for: start), through: firstEnd)
        store.toggleMeeting(at: start)
        store.refresh(at: firstEnd)
        let gross = 600 * store.perSecond
        precondition(store.meetingRunning && store.todayMeetingSeconds == 600 && store.todayMeetingCost == gross)
        precondition(store.todayEarned == automaticIncome && !store.moyuRunning)
        let after = store.punchLedger.totals(for: calendar.startOfDay(for: start), through: firstEnd)
        precondition(after.workedSeconds == ledger.workedSeconds && after.gross.earned == ledger.gross.earned)

        store.selectIncomeBasis(.takeHome)
        let multiplier = store.payrollEstimate(for: settings)!.takeHome / settings.monthlySalary
        precondition(store.todayMeetingSeconds == 600 && multiplier < 1)
        precondition(abs(store.todayMeetingCost - gross * multiplier) < 0.000_001)
        store.toggleMeeting(at: firstEnd)
        precondition(!store.meetingRunning && store.todayMeetingSeconds == 600)

        let secondStart = firstEnd.addingTimeInterval(300)
        let secondEnd = secondStart.addingTimeInterval(180)
        store.toggleMeeting(at: secondStart)
        let reopened = AppStore(defaults: defaults, now: secondEnd)
        precondition(reopened.meetingRunning && reopened.todayMeetingSeconds == 780)
        reopened.toggleMeeting(at: secondEnd)
        let settled = AppStore(defaults: defaults, now: secondEnd)
        precondition(!settled.meetingRunning && settled.todayMeetingSeconds == 780)

        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))!
        settled.toggleMeeting(at: midnight.addingTimeInterval(-120))
        settled.refresh(at: midnight.addingTimeInterval(-60))
        precondition(settled.todayMeetingSeconds == 840)
        settled.refresh(at: midnight)
        precondition(settled.meetingRunning && settled.todayMeetingSeconds == 0)
        precondition(settled.meetingSeconds(on: start, through: midnight.addingTimeInterval(60)) == 900)
        precondition(settled.meetingSeconds(on: midnight, through: midnight.addingTimeInterval(60)) == 60)
        settled.toggleMeeting(at: midnight.addingTimeInterval(180))
        precondition(!settled.meetingRunning && settled.todayMeetingSeconds == 180)

        let nextDay = AppStore(defaults: defaults, now: midnight.addingTimeInterval(3600))
        precondition(nextDay.meetingSeconds(on: start, through: nextDay.now) == 900)
        precondition(nextDay.meetingSeconds(on: midnight, through: nextDay.now) == 180)

        settled.restoreFactoryDefaults(in: suite)
        precondition(settled.todayMeetingSeconds == 0 && settled.todayMeetingCost == 0)
        precondition(!settled.meetingRunning && !settled.canToggleMeeting)

        let legacyData = try! JSONSerialization.data(withJSONObject: [
            "completedDay": AppStore.dayKey(start), "completedSeconds": 420,
            "startedAt": start.timeIntervalSinceReferenceDate
        ])
        defaults.set(legacyData, forKey: "meetingTimerV1")
        let migrated = AppStore(defaults: defaults, now: firstEnd)
        precondition(migrated.meetingRunning && migrated.todayMeetingSeconds == 1020)
        migrated.toggleMeeting(at: firstEnd)
        defaults.set(16_000.0, forKey: "salary")
        let migratedHistory = AppStore(defaults: defaults, now: midnight)
        precondition(!migratedHistory.meetingRunning && migratedHistory.todayMeetingSeconds == 0)
        precondition(migratedHistory.meetingSeconds(on: start, through: midnight) == 1020)
    }

    private static func testHourlyBands() {
        let day = Date(timeIntervalSinceReferenceDate: 0)
        let end = day.addingTimeInterval(8 * 3600)
        let regular = PunchShift(start: day, end: end, day: day,
                                 period: DateInterval(start: day, end: end),
                                 scheduled: DateInterval(start: day, end: end),
                                 grossPerSecond: 100 / 3600, takeHomePerSecond: 80 / 3600,
                                 normalSeconds: 8 * 3600, accruesByHour: true, tracksOvertimeCost: true,
                                 settlement: .manual)
        func band(_ hourly: Double?, basis: IncomeBasis = .gross) -> PunchHourlyBand? {
            PunchHourlyBand(display: .init(basis: basis, amounts: .init(), effectiveHourly: hourly), shifts: [regular])
        }
        precondition(band(74.99) == .below75 && band(75) == .from75 && band(89.99) == .from75
                     && band(90) == .from90 && band(120) == .from90,
                     "日历颜色应按未四舍五入的比例划分，75% 和 90% 划入较高档")
        precondition(band(72, basis: .takeHome) == .from90 && band(72) == .below75,
                     "等效时薪与正常时薪必须按同一税前或到手口径比较")
        precondition(band(nil) == nil, "没有可用的等效时薪时不应上色")

        var continued = regular
        continued.start = end
        continued.end = end.addingTimeInterval(3600)
        continued.overtimeContinuation = true
        let shifts = [regular, continued]
        let display = PunchLedger.totals(shifts, through: continued.end!).display(in: .takeHome)
        precondition(PunchHourlyBand(display: display, shifts: shifts) == .from75,
                     "续加班应降低当日等效时薪，但正常时薪仍取首笔正常打卡的记录")
    }

    private static func testScheduledReminders() {
        let suite = "com.niuma.punch-reminder-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(16_000.0, forKey: "salary")

        let calendar = Calendar.current
        let morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        let evening = calendar.date(byAdding: .hour, value: 9, to: morning)!
        let nextMorning = calendar.date(byAdding: .day, value: 1, to: morning)!
        let weekend = calendar.date(byAdding: .day, value: 5, to: morning)!
        let store = AppStore(defaults: defaults, now: morning)

        assert(store.scheduledPunchReminder(at: morning.addingTimeInterval(-1)) == nil, "到点前不能提醒")
        assert(store.scheduledPunchReminder(at: evening) == nil, "没有进行中的班次不提醒下班")
        assert(store.scheduledPunchReminder(at: weekend) == nil, "休息日不提醒")

        let lateMorning = morning.addingTimeInterval(5 * 60)
        let lateStart = AppStore(defaults: defaults, now: lateMorning)
        let start = lateStart.scheduledPunchReminder(at: lateMorning)!
        assert(start.kind == .clockIn && start.minutes == 9 * 60 && lateStart.punchLedger.active == nil,
               "迟开机应补弹一次，显示原上班时间并等待点击")
        let stillWaiting = lateMorning.addingTimeInterval(5 * 60)
        assert(AppStore(defaults: defaults, now: stillWaiting).scheduledPunchReminder(at: stillWaiting)?.kind == .clockIn,
               "未打卡也未手动关闭时，超时或重启后仍应继续保留提醒")
        lateStart.markPunchReminderShown(start)
        let reopened = AppStore(defaults: defaults, now: lateMorning)
        let checkIn = lateMorning.addingTimeInterval(10)
        assert(reopened.scheduledPunchReminder(at: checkIn) == nil, "手动关闭或打卡后，同一提醒重启也不能重复弹出")
        assert(reopened.canUsePunchReminder(start, at: checkIn), "应按点击时刻打卡")
        assert(reopened.clockIn(at: checkIn) == nil, "应能从提醒完成上班打卡")
        assert(!reopened.canUsePunchReminder(start, at: checkIn), "已打上班卡后旧提醒失效")

        let lateEvening = evening.addingTimeInterval(5 * 60)
        reopened.refresh(at: lateEvening)
        let end = reopened.scheduledPunchReminder(at: lateEvening)!
        assert(end.kind == .clockOut && end.minutes == 18 * 60 && reopened.canUsePunchReminder(end, at: lateEvening),
               "下班后唤醒仍应提醒未结束班次")
        let muchLaterEvening = lateEvening.addingTimeInterval(30 * 60)
        assert(reopened.scheduledPunchReminder(at: muchLaterEvening)?.kind == .clockOut,
               "未打卡下班也未手动关闭时，下班提醒应持续有效")
        reopened.markPunchReminderShown(end)
        assert(reopened.clockOut(at: lateEvening) == nil && !reopened.canUsePunchReminder(end, at: lateEvening),
               "完成下班打卡后旧提醒失效")
        assert(reopened.scheduledPunchReminder(at: nextMorning)?.kind == .clockIn, "次日应重新提醒")

        var settings = reopened.settings
        settings.punchReminderEnabled = false
        assert(reopened.applySettings(settings) == nil, "应能关闭提醒")
        let disabled = AppStore(defaults: defaults, now: nextMorning)
        assert(!disabled.settings.punchReminderEnabled && disabled.scheduledPunchReminder(at: nextMorning) == nil,
               "应记住关闭设置并停止提醒")
    }
}
