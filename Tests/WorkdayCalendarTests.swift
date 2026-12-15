import Foundation

@main
struct WorkdayCalendarTests {
    @MainActor
    static func main() async throws {
        let calendar = Calendar.current
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        func close(_ actual: Double, _ expected: Double) -> Bool {
            abs(actual - expected) < 0.001
        }
        func suite() -> (String, UserDefaults) {
            let name = "com.niuma.workday-tests." + UUID().uuidString
            let defaults = UserDefaults(suiteName: name)!
            defaults.set(18000.0, forKey: "salary")
            defaults.set([2, 3, 4, 5, 6], forKey: "weekdays")
            return (name, defaults)
        }
        func cache(_ years: [WorkdayYear], in defaults: UserDefaults) throws {
            defaults.set(try JSONEncoder().encode(years), forKey: "workdayCalendar")
        }
        func waitForSync(_ store: AppStore) async {
            for _ in 0..<200 where store.isWorkdaySyncing {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            expect(!store.isWorkdaySyncing, "同步未完成")
        }

        // 国庆休假与周六补班；春节包含超过一周的连续假期。
        let days = (1...7).map { WorkdayYear.Day(date: String(format: "2026-10-%02d", $0), isOffDay: true) }
            + [WorkdayYear.Day(date: "2026-10-10", isOffDay: false)]
            + (15...23).map { WorkdayYear.Day(date: String(format: "2026-02-%02d", $0), isOffDay: true) }
        let current = WorkdayYear(year: 2026, papers: ["https://www.gov.cn/"], days: days)
        expect(current.isValid(for: 2026), "有效公告应通过校验")
        expect(!WorkdayYear(year: 2027, papers: [], days: []).isPublished, "空年度文件不可视为已发布")
        let invalid = WorkdayYear(year: 2026, papers: ["https://www.gov.cn/"],
                                  days: [.init(date: "2026-02-30", isOffDay: true)])
        expect(!invalid.isValid(for: 2026), "无效日期应被拒绝")

        let (name, defaults) = suite()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "workdaySyncEnabled")
        defaults.set(1, forKey: "payday")
        try cache([current], in: defaults)
        let saturday = AppStore(defaults: defaults, now: date(2026, 10, 10))
        expect(!saturday.isWorkday(date(2026, 10, 1)), "法定假日应休息")
        expect(saturday.isWorkday(date(2026, 10, 10)), "调休补班周六应出勤")
        expect(saturday.scheduledPunchReminder(at: date(2026, 10, 1, 9)) == nil
               && saturday.scheduledPunchReminder(at: date(2026, 10, 10, 9))?.kind == .clockIn,
               "打卡提醒应跳过法定假日并覆盖调休补班")
        expect(saturday.workdaysThisMonth == 18, "国庆和补班应修正本月工作日")
        expect(saturday.status == .working, "补班日应显示上班状态")
        expect(close(saturday.dayRate, 1000), "日薪应按修正后的工作日计算")
        expect(close(saturday.todayEarned, 125), "补班日的今日收入应正常计算")
        expect(close(saturday.displayedPayCycleEarned, 2125), "本期收入应排除假日并计入补班")

        let (specialName, specialDefaults) = suite()
        defer { specialDefaults.removePersistentDomain(forName: specialName) }
        specialDefaults.set(true, forKey: "workdaySyncEnabled")
        try cache([current], in: specialDefaults)
        let special = AppStore(defaults: specialDefaults, now: date(2026, 10, 12))
        var specialSettings = special.settings
        specialSettings.payday = AppSettings.linZijinPayday
        expect(special.applySettings(specialSettings) == nil && special.daysToPayday == 1,
               "林子晋日应排除国庆假日，并计入 10 日补班")
        expect(special.clockIn(at: date(2026, 10, 12, 9)) == nil
               && special.clockOut(at: date(2026, 10, 12, 18)) == nil,
               "发薪日前的打卡应能结算")
        let beforeSpecialDay = special.payCycle(containing: special.now)
        expect(beforeSpecialDay.end == date(2026, 10, 13, 0)
               && special.resolvedPayday(inMonthOf: special.now) == beforeSpecialDay.end
               && special.punchLedger.confirmedTotals(for: beforeSpecialDay).workedSeconds == 8 * 3600,
               "账本应在林子晋日换期")
        let reopenedSpecial = AppStore(defaults: specialDefaults, now: date(2026, 10, 13, 0))
        let specialCycle = reopenedSpecial.payCycle(containing: reopenedSpecial.now)
        expect(reopenedSpecial.payday == AppSettings.linZijinPayday && reopenedSpecial.daysToPayday == 0
               && specialCycle.start == date(2026, 10, 13, 0) && specialCycle.end == date(2026, 11, 6, 0)
               && reopenedSpecial.displayedPayCycleEarned == 0
               && reopenedSpecial.punchLedger.confirmedTotals(for: specialCycle).workedSeconds == 0,
               "发薪倒计时、累计收入和账本应同时切换到新一期")

        let (cycleName, cycleDefaults) = suite()
        defer { cycleDefaults.removePersistentDomain(forName: cycleName) }
        let monthlySalary = 36_000.0
        cycleDefaults.set(monthlySalary, forKey: "salary")
        cycleDefaults.set(Array(1...7), forKey: "weekdays")
        cycleDefaults.set(10, forKey: "payday")
        let beforePayday = AppStore(defaults: cycleDefaults, now: date(2026, 11, 9, 13))
        expect(beforePayday.resolvedPayday(inMonthOf: beforePayday.now) == date(2026, 11, 10, 0),
               "日历发薪标记应使用设置中的日期，而不是当前账期的起始日")
        let octoberGross = 22 * monthlySalary / 31
        let novemberGross = (8 + 3.0 / 8) * monthlySalary / 30
        expect(close(beforePayday.displayedPayCycleEarned, octoberGross + novemberGross),
               "发薪日前应从上月发薪日算起，并按各月出勤天数累加")
        beforePayday.menuBarMode = .month
        expect(beforePayday.menuBarTitle == "🐂 ¥" + Fmt.money(octoberGross + novemberGross, decimals: 0),
               "菜单栏本期金额应与面板使用相同发薪周期")
        var payroll = PayrollSettings()
        payroll.enabled = true
        let octoberNet = Payroll.estimate(gross: monthlySalary, settings: payroll, year: 2026, month: 10).takeHome
        let novemberNet = Payroll.estimate(gross: monthlySalary, settings: payroll, year: 2026, month: 11).takeHome
        expect(close(beforePayday.payCycleEarned(from: 10, in: .takeHome, payroll: payroll),
                     22 * octoberNet / 31 + (8 + 3.0 / 8) * novemberNet / 30),
               "跨月到手收入应按两个月各自的估算累加")
        let paydayMidnight = AppStore(defaults: cycleDefaults, now: date(2026, 11, 10, 0))
        let paydayMorning = AppStore(defaults: cycleDefaults, now: date(2026, 11, 10, 10))
        expect(paydayMidnight.displayedPayCycleEarned == 0 && paydayMidnight.daysToPayday == 0
               && close(paydayMorning.displayedPayCycleEarned, monthlySalary / 30 / 8),
               "发薪日零点应开启新周期，并计入当天已经完成的工时")

        let spring = AppStore(defaults: defaults, now: date(2026, 2, 15))
        expect(spring.status == .restDay, "春节期间应为休息日")
        expect(spring.nextWorkdayText == "2 月 24 日 09:00", "长假之后应找到真实的下次开工日")

        let newer = WorkdayYear(year: 2027, papers: ["https://www.gov.cn/"],
                                days: [.init(date: "2026-12-31", isOffDay: true)])
        let older = WorkdayYear(year: 2026, papers: ["https://www.gov.cn/"],
                                days: [.init(date: "2026-12-31", isOffDay: false)])
        try cache([older, newer], in: defaults)
        let boundary = AppStore(defaults: defaults, now: date(2026, 12, 31))
        expect(!boundary.isWorkday(date(2026, 12, 31)), "跨年日期应优先使用下一年通知")

        saturday.setWorkdaySyncEnabled(false)
        expect(!saturday.isWorkday(date(2026, 10, 10)), "关闭同步应恢复每周出勤设置")
        expect(saturday.workdaysThisMonth == 22, "关闭同步后应按所选星期计算")

        let (syncName, syncDefaults) = suite()
        defer { syncDefaults.removePersistentDomain(forName: syncName) }
        let synced = AppStore(defaults: syncDefaults, now: date(2026, 10, 10), fetchWorkdayYear: { year in
            year == 2026 ? .available(current) : .unavailable
        })
        synced.setWorkdaySyncEnabled(true)
        await waitForSync(synced)
        expect(synced.workdaysThisMonth == 18, "同步完成后应立即更新收入数据")
        expect(synced.workdaySyncStatus.contains("2027") && synced.workdaySyncStatus.contains("不可用"),
               "未发布的次年数据应明确提示")
        let reopened = AppStore(defaults: syncDefaults, now: date(2026, 10, 10))
        expect(reopened.workdaySyncEnabled && reopened.workdaysThisMonth == 18, "日历应在重启后从缓存恢复")

        let (autoName, autoDefaults) = suite()
        defer { autoDefaults.removePersistentDomain(forName: autoName) }
        autoDefaults.set(true, forKey: "workdaySyncEnabled")
        autoDefaults.set(date(2026, 10, 9), forKey: "workdayCalendarLastAttempt")
        let notDue = AppStore(defaults: autoDefaults, now: date(2026, 10, 10), fetchWorkdayYear: { _ in .available(current) })
        notDue.updateWorkdaysIfNeeded()
        expect(!notDue.isWorkdaySyncing, "七天内不应反复自动联网")
        let due = AppStore(defaults: autoDefaults, now: date(2026, 10, 17), fetchWorkdayYear: { year in
            year == 2026 ? .available(current) : .unavailable
        })
        due.updateWorkdaysIfNeeded()
        await waitForSync(due)
        expect(due.workdayYears.contains(where: { $0.year == 2026 }), "超过七天应自动更新日历")

        let offline = AppStore(defaults: syncDefaults, now: date(2026, 10, 10), fetchWorkdayYear: { _ in .failed })
        offline.syncWorkdays()
        await waitForSync(offline)
        expect(offline.workdaysThisMonth == 18, "网络失败时不能丢弃已缓存的日历")
        expect(offline.workdaySyncStatus.contains("失败"), "网络失败应提示用户")

        let (emptyName, emptyDefaults) = suite()
        defer { emptyDefaults.removePersistentDomain(forName: emptyName) }
        emptyDefaults.set([2], forKey: "weekdays")
        emptyDefaults.set(true, forKey: "workdaySyncEnabled")
        let february = WorkdayYear(year: 2026, papers: ["https://www.gov.cn/"], days:
            [2, 9, 16, 23].map { .init(date: String(format: "2026-02-%02d", $0), isOffDay: true) })
        try cache([february], in: emptyDefaults)
        let noWorkdays = AppStore(defaults: emptyDefaults, now: date(2026, 2, 10))
        expect(noWorkdays.workdaysThisMonth == 0 && noWorkdays.dayRate == 0, "无出勤日时不能除零或显示虚构的出勤天数")
        noWorkdays.payday = AppSettings.linZijinPayday
        expect(noWorkdays.payCycle(containing: noWorkdays.now).end == date(2026, 2, 28, 0),
               "整月没有工作日时，林子晋日应取月末")
        noWorkdays.setWorkdaySyncEnabled(false)
        expect(noWorkdays.payCycle(containing: noWorkdays.now).end == date(2026, 2, 23, 0),
               "不足五个工作日时，应取当月最后一个工作日")

        let (cancelName, cancelDefaults) = suite()
        defer { cancelDefaults.removePersistentDomain(forName: cancelName) }
        let cancelled = AppStore(defaults: cancelDefaults, now: date(2026, 10, 10), fetchWorkdayYear: { _ in
            try? await Task.sleep(nanoseconds: 150_000_000)
            return .available(current)
        })
        cancelled.setWorkdaySyncEnabled(true)
        cancelled.setWorkdaySyncEnabled(false)
        try? await Task.sleep(nanoseconds: 200_000_000)
        expect(!cancelled.workdaySyncEnabled && !cancelled.isWorkdaySyncing && cancelled.workdayYears.isEmpty,
               "关闭同步后，未完成的请求不能重新写入数据")

        print("工作日日历测试通过")
    }
}
