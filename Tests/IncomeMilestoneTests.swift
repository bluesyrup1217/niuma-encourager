import Foundation

@main
struct IncomeMilestoneTests {
    @MainActor
    static func main() async {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }

        var tracker = IncomeMilestoneTracker()
        func earned(_ amount: Double, day: String = "2026-11-06", enabled: Bool = true,
                    step: Double = 100, revision: Int = 0) -> Bool {
            tracker.shouldCelebrate(earned: amount, day: day, enabled: enabled, step: step, revision: revision)
        }
        expect(!earned(250), "启动时不补放已达到的里程碑")
        expect(!earned(299.99), "未达到下一个百元不能触发")
        expect(earned(300), "达到下一个百元应触发")
        expect(!earned(300), "同一里程碑不能重复触发")
        expect(earned(700), "跨过多个里程碑只触发一次")
        expect(!earned(701), "不能排队补放跳过的里程碑")
        expect(!earned(650) && !earned(700), "时间回拨后不能重复庆祝")
        expect(earned(800), "回拨后仍能触发新的里程碑")

        expect(!earned(0, day: "2026-11-07"), "跨日应重置累计基线")
        expect(earned(100, day: "2026-11-07"), "新一天从首个里程碑开始")
        expect(!earned(600, revision: 1), "修改工资或工作日不能触发礼炮")
        expect(earned(700, revision: 1), "修改后仍可触发后续里程碑")
        expect(!earned(700, step: 50, revision: 1), "修改间隔不能补放礼炮")
        expect(earned(750, step: 50, revision: 1), "新的间隔应立即生效")
        expect(!earned(800, enabled: false, step: 50, revision: 1), "关闭特效应禁用触发")
        expect(!earned(850, step: 50, revision: 1), "重新开启时不能补放")
        expect(earned(900, step: 50, revision: 1), "重新开启后后续里程碑正常触发")

        for invalid in [0.0, -1, 0.01, 1.25, .infinity, .nan] {
            expect(!earned(100, step: invalid), "无效间隔应安全禁用")
        }
        for invalid in [Double.infinity, .nan, Double.greatestFiniteMagnitude] {
            expect(!earned(invalid), "无效收入不能触发或崩溃")
        }
        expect(!earned(-10), "负值不能触发")
        expect(!earned(99.99) && earned(99.996), "应在界面金额显示到 100.00 时触发")
        expect(!earned(0.99, step: 1) && earned(1, step: 1), "最小档位为一元")
        expect(!earned(1.98, step: 1) && earned(2.01, step: 1), "刷新跳过整元时仍应触发该档位")

        var takeHomeTracker = IncomeMilestoneTracker()
        func observe(_ gross: Double, multiplier: Double = 0.8) -> Bool {
            takeHomeTracker.shouldCelebrate(earned: gross, day: "2026-11-06", enabled: true,
                                            step: 1, revision: 0, incomeMultiplier: multiplier)
        }
        expect(!observe(123.8) && !observe(124) && !observe(124.99) && observe(125),
               "到手模式应等显示的到手收入达到整元")
        expect(!observe(125.01) && !observe(125.01, multiplier: 1) && observe(126, multiplier: 1),
               "切换金额口径应重建基线并继续检测下一个档位")
        expect(!observe(126, multiplier: 0.9) && observe(127, multiplier: 0.9),
               "到手比例改变时不应为重算的金额补放")

        let suiteName = "com.niuma.income-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let calendar = Calendar.current
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 10))!
        let year = WorkdayYear(year: 2026, papers: ["https://www.gov.cn/"],
                               days: [.init(date: "2026-11-06", isOffDay: true)])
        let store = AppStore(defaults: defaults, now: date, fetchWorkdayYear: { yearNumber in
            yearNumber == 2026 ? .available(year) : .unavailable
        })
        expect(store.incomeCelebrationEnabled && store.incomeCelebrationStep == 100,
               "默认开启收入礼炮，每 100 元触发")
        store.incomeCelebrationEnabled = false
        store.incomeCelebrationStep = 50
        let reopened = AppStore(defaults: defaults, now: date)
        expect(!reopened.incomeCelebrationEnabled && reopened.incomeCelebrationStep == 50,
               "特效开关和金额应持久化")
        defaults.set(50.5, forKey: "incomeCelebrationStep")
        expect(AppStore(defaults: defaults, now: date).incomeCelebrationStep == 51,
               "旧版的小数间隔应向上取整")

        let initialRevision = store.incomeSettingsRevision
        store.monthlySalary = 18000
        expect(store.incomeSettingsRevision != initialRevision, "工资改变应重建基线")
        let salaryRevision = store.incomeSettingsRevision
        store.monthlySalary = 18000
        expect(store.setPrivacyPassword("测试密码", confirmation: "测试密码") == nil && store.setPrivacyMode(true) == nil,
               "应能开启隐私模式")
        store.menuBarMode = .hourly
        store.payday = 15
        expect(store.incomeSettingsRevision == salaryRevision, "无关设置和相同工资不能影响基线")
        let incomeChanges: [() -> Void] = [
            { store.weekdays = [2, 3, 4, 5] },
            { store.startMinutes += 15 },
            { store.endMinutes -= 15 },
            { store.lunchEnabled.toggle() },
            { store.lunchStart += 5 },
            { store.lunchEnd -= 5 }
        ]
        for change in incomeChanges {
            let previous = store.incomeSettingsRevision
            change()
            expect(store.incomeSettingsRevision != previous, "影响收入的工时设置应重建基线")
        }
        store.setWorkdaySyncEnabled(true)
        let beforeSync = store.incomeSettingsRevision
        for _ in 0..<200 where store.isWorkdaySyncing {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(!store.isWorkdaySyncing && store.incomeSettingsRevision != beforeSync,
               "同步日历导致收入修正时应重建基线")
        store.syncWorkdays()
        let beforeRepeatSync = store.incomeSettingsRevision
        for _ in 0..<200 where store.isWorkdaySyncing {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(!store.isWorkdaySyncing && store.incomeSettingsRevision == beforeRepeatSync,
               "重复同步相同日历不应重建基线")
        verifyWorkEncouragement()
        print("收入里程碑测试通过")
    }

    private static func verifyWorkEncouragement() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }

        let suiteName = "com.niuma.encouragement-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(18000.0, forKey: "salary")
        var tracker = WorkEncouragementTracker()
        func observe(_ hour: Int, _ minute: Int, second: Int = 0, day: Int = 6) -> Bool {
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day,
                                                                  hour: hour, minute: minute, second: second))!
            return tracker.shouldEncourage(in: AppStore(defaults: defaults, now: date))
        }

        expect(!observe(9, 25), "旧版设置默认关闭定时加油")
        defaults.set(true, forKey: "workEncouragementEnabled")
        expect(!observe(9, 25), "启动或启用时不补放已达到的分钟档")
        expect(!observe(9, 49, second: 59) && observe(9, 50), "每 25 分钟触发一次")
        expect(!observe(9, 50, second: 1), "同一时间档不能重复播放")
        expect(!observe(12, 30) && !observe(13, 19) && observe(13, 20),
               "午休暂停，下午接着累计有效工作时间")
        expect(!observe(13, 10) && !observe(13, 20), "时钟回拨不能重复播放")
        expect(!observe(13, 46) && observe(14, 10), "长时间挂起后跳过错过的提示")
        defaults.set(30, forKey: "encouragementMinutes")
        expect(!observe(14, 30) && observe(15, 0), "变更间隔以当前进度重建基线")
        expect(!observe(18, 0) && !observe(9, 30, day: 7), "下班和休息日不播放")
        expect(!observe(8, 59, day: 9) && observe(9, 30, day: 9),
               "下个工作日重新累计")
    }
}
