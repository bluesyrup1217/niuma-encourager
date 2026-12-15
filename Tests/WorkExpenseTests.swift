import Foundation

@main
struct WorkExpenseTests {
    static func main() {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        func near(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.000_001 }

        let suite = "com.niuma.work-expense-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let calendar = Calendar.current
        func date(_ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }

        let store = AppStore(defaults: defaults, now: date(11, 12, 10))
        var settings = store.settings
        settings.monthlySalary = 16_000
        settings.payday = 10
        expect(store.applySettings(settings) == nil, "应能配置测试月薪与发薪日")
        expect(store.clockIn(at: date(11, 12, 9)) == nil, "应能打卡上班")

        let incomeBefore = store.todayEarned
        let punchBefore = store.punchLedger.totals(for: date(11, 12, 0), through: date(11, 12, 10))

        // 金额与备注校验
        for invalid in [0.0, -5.0, 0.004, .nan, .infinity] {
            expect(store.addWorkExpense(amount: invalid, category: .coffee, note: "美式", at: date(11, 12, 10)) == .invalidAmount,
                   "应拒绝无效金额")
        }
        let longNote = String(repeating: "支", count: WorkExpense.noteLimit + 1)
        expect(store.addWorkExpense(amount: 20, category: .other, note: longNote, at: date(11, 12, 10)) == .noteTooLong,
               "应拒绝超长支出详情")

        // 记账、分类、去空白、四舍五入与按时间倒序
        expect(store.addWorkExpense(amount: 12.345, category: .commute, note: "  地铁往返  ", at: date(11, 12, 9, 15)) == nil,
               "应能记录通勤支出")
        expect(store.addWorkExpense(amount: 28, category: .coffee, note: " ", at: date(11, 12, 10, 0)) == nil,
               "详情留空时应允许记录并回退分类名称")
        // 上一个发薪周期（10/10 - 11/10）的支出
        expect(store.addWorkExpense(amount: 45, category: .meal, note: "加班晚餐", at: date(11, 8, 19, 30)) == nil,
               "应能记录上一个发薪周期的支出")

        // 独立统计，不影响自动计薪与打卡账本
        let punchAfter = store.punchLedger.totals(for: date(11, 12, 0), through: date(11, 12, 10))
        expect(store.todayEarned == incomeBefore && punchAfter.gross.earned == punchBefore.gross.earned
               && punchAfter.display(in: .gross).effectiveHourly == punchBefore.display(in: .gross).effectiveHourly,
               "自费支出不应影响今日收入或打卡账本等效时薪")

        let todayList = store.workExpenses(on: date(11, 12, 0))
        expect(todayList.count == 2, "当天应有 2 笔支出")
        expect(todayList[0].category == .coffee && todayList[0].displayTitle == "咖啡" && near(todayList[0].amount, 28),
               "当天列表应按时间倒序排列，空备注展示分类名")
        expect(todayList[1].category == .commute && todayList[1].note == "地铁往返" && near(todayList[1].amount, 12.35),
               "应去除首尾空白并保留两位小数")
        expect(near(store.workExpenseTotal(on: date(11, 12, 0)), 40.35), "当天合计应准确")
        expect(near(store.currentPayCycleExpenseTotal, 40.35) && store.currentPayCycleExpenses.count == 2,
               "本期累计应只包含当前发薪周期的支出")

        let previousPeriod = store.payCycle(containing: date(11, 8, 12))
        expect(near(store.workExpenseTotal(in: previousPeriod), 45), "上期累计应包含 11 月 8 日的支出")

        // 跨重启持久化与删除
        let reopened = AppStore(defaults: defaults, now: date(11, 12, 11))
        expect(near(reopened.currentPayCycleExpenseTotal, 40.35) && reopened.workExpenses.entries.count == 3,
               "支出记录应跨应用重启持久化")
        expect(reopened.deleteWorkExpense(id: UUID()) == .notFound, "删除不存在的记录应返回 notFound")

        // 隐私模式保护
        expect(reopened.setPrivacyPassword("pass1234", confirmation: "pass1234") == nil, "应能设置隐私密码")
        expect(reopened.setPrivacyMode(true) == nil && !reopened.canRecordWorkExpense, "隐私模式下应禁止记账")
        expect(reopened.addWorkExpense(amount: 10, category: .office, note: "笔", at: date(11, 12, 11)) == .privacyLocked,
               "隐私锁定时应拒绝新增支出")
        expect(reopened.updateWorkExpense(id: todayList[0].id, amount: 30, category: .office, note: "改") == .privacyLocked,
               "隐私锁定时应拒绝修改支出")
        expect(reopened.deleteWorkExpense(id: todayList[0].id) == .privacyLocked, "隐私锁定时应拒绝删除支出")
        expect(reopened.setPrivacyMode(false, password: "pass1234") == nil && reopened.canRecordWorkExpense,
               "解锁后应恢复记账能力")

        // 修改支出：校验、保留原日期时间、跨重启持久化
        let original = todayList[1]
        expect(reopened.updateWorkExpense(id: UUID(), amount: 15, category: .office, note: "不存在") == .notFound,
               "修改不存在的支出应返回 notFound")
        for invalid in [0.0, -1.0, 0.004, .nan, .infinity] {
            expect(reopened.updateWorkExpense(id: original.id, amount: invalid, category: .office, note: "无效") == .invalidAmount,
                   "修改时应拒绝无效金额")
        }
        expect(reopened.updateWorkExpense(id: original.id, amount: 15, category: .office, note: longNote) == .noteTooLong,
               "修改时应拒绝超长详情")
        expect(reopened.updateWorkExpense(id: original.id, amount: 650.004, category: .office, note: "  GPT Plus  ") == nil,
               "应能修改支出金额、分类与详情")
        let afterUpdate = AppStore(defaults: defaults, now: date(11, 12, 11))
        let updatedEntry = afterUpdate.workExpenses(on: date(11, 12, 0)).first { $0.id == original.id }
        expect(updatedEntry != nil && updatedEntry!.date == original.date && updatedEntry!.day == original.day
               && near(updatedEntry!.amount, 650) && updatedEntry!.category == .office && updatedEntry!.note == "GPT Plus",
               "修改后应保留原记录日期和时间，并持久化新金额、分类和详情")
        expect(near(afterUpdate.currentPayCycleExpenseTotal, 678), "修改后本期合计应同步更新")
        expect(afterUpdate.updateWorkExpense(id: original.id, amount: 650, category: .office, note: "GPT Plus") == nil,
               "未改动内容的重复保存应成功返回")

        expect(afterUpdate.deleteWorkExpense(id: todayList[0].id) == nil, "应能删除指定支出")
        let afterDelete = AppStore(defaults: defaults, now: date(11, 12, 11))
        expect(near(afterDelete.currentPayCycleExpenseTotal, 650) && afterDelete.workExpenses(on: date(11, 12, 0)).count == 1,
               "删除后应持久化并更新本期合计")

        // 指定任意日期添加支出（历史日期、当天、未来日期）
        let pastDay = calendar.startOfDay(for: date(11, 9, 0))
        expect(afterDelete.addWorkExpense(amount: 18.5, category: .commute, note: "地铁",
                                          on: pastDay, now: date(11, 12, 14, 20)) == nil,
               "应能为历史日期添加支出")
        expect(afterDelete.addWorkExpense(amount: 32, category: .meal, note: "午餐",
                                          on: pastDay, now: date(11, 12, 14, 25)) == nil,
               "应能为同一历史日期连续添加支出")
        let pastEntries = afterDelete.workExpenses(on: pastDay)
        expect(pastEntries.count == 2
               && pastEntries.allSatisfy({ calendar.isDate($0.day, inSameDayAs: pastDay) && calendar.isDate($0.date, inSameDayAs: pastDay) })
               && pastEntries[0].note == "午餐" && pastEntries[1].note == "地铁"
               && near(afterDelete.workExpenseTotal(on: pastDay), 50.5),
               "历史日期支出应归入目标日期并按添加顺序倒序展示")
        expect(near(afterDelete.workExpenseTotal(in: previousPeriod), 95.5),
               "历史日期支出应自动计入其所属发薪周期")

        let futureDay = calendar.startOfDay(for: date(11, 25, 0))
        expect(afterDelete.addWorkExpense(amount: 120, category: .office, note: "键盘",
                                          on: futureDay, now: date(11, 12, 14, 30)) == nil,
               "应能为未来任意日期添加支出")
        let futureEntries = afterDelete.workExpenses(on: futureDay)
        expect(futureEntries.count == 1 && calendar.isDate(futureEntries[0].day, inSameDayAs: futureDay)
               && near(afterDelete.currentPayCycleExpenseTotal, 770),
               "未来日期支出应归入对应日期和所属发薪周期")

        let sameDayNow = date(11, 12, 15, 45)
        expect(afterDelete.addWorkExpense(amount: 16, category: .coffee, note: "拿铁",
                                          on: date(11, 12, 0), now: sameDayNow) == nil,
               "指定当天日期添加支出应成功")
        let sameDayAdded = afterDelete.workExpenses(on: date(11, 12, 0)).first { $0.note == "拿铁" }
        expect(sameDayAdded != nil && sameDayAdded!.date == sameDayNow,
               "指定当天添加支出应保留当前时间戳")

        // 恢复出厂设置应清空支出
        afterDelete.restoreFactoryDefaults(in: suite)
        expect(afterDelete.workExpenses.entries.isEmpty && afterDelete.currentPayCycleExpenseTotal == 0,
               "恢复出厂设置应清空内存支出")
        expect(AppStore(defaults: defaults, now: date(11, 12, 11)).workExpenses.entries.isEmpty,
               "恢复出厂设置应清空本机持久化的支出")

        // 损坏数据保护
        defaults.set(Data("corrupted".utf8), forKey: "workExpensesV1")
        let damaged = AppStore(defaults: defaults, now: date(11, 12, 11))
        expect(damaged.workExpensesUnavailable && !damaged.canRecordWorkExpense, "损坏数据时应标记不可用并禁止写入")
        expect(damaged.addWorkExpense(amount: 15, category: .meal, note: "午饭", at: date(11, 12, 12)) == .unavailable,
               "损坏数据时不应覆盖原有数据")
        expect(damaged.updateWorkExpense(id: original.id, amount: 15, category: .meal, note: "午饭") == .unavailable,
               "损坏数据时应拒绝修改")

        print("自费上班支出测试通过")
    }
}
