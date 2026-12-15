import Foundation

@main
struct DailyAdviceTests {
    @MainActor
    static func main() async {
        let suite = "niuma.daily-advice.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(18_000.0, forKey: "salary")
        let store = AppStore(defaults: defaults, now: date(9, 8))
        for day in [9, 10, 11] {
            precondition(store.clockIn(at: date(day, 9)) == nil)
            precondition(store.clockOut(at: date(day, 19)) == nil)
        }

        var sent: [DailyAdviceInput] = []
        let advice = DailyAdvice(defaults: defaults, token: { "test-token" }) { input, token in
            precondition(token == "test-token")
            sent.append(input)
            return "安排好节奏，给自己留出休息时间。"
        }
        advice.update(store: store, at: date(12, 10))
        precondition(advice.state == .disabled)
        advice.setEnabled(true, store: store, at: date(12, 8))
        precondition(advice.state == .waiting && sent.isEmpty)
        advice.update(store: store, at: date(12, 9))
        advice.update(store: store, at: date(12, 9, 1))
        precondition(advice.state == .loading)
        await waitFor { advice.state != .loading }
        precondition(advice.state == .ready("安排好节奏，给自己留出休息时间。"))
        precondition(sent.count == 1)
        precondition(sent[0].yesterday.daysWorked == 1 && sent[0].yesterday.workMinutes == 540)
        precondition(sent[0].yesterday.overtimeMinutes == 60)
        precondition(sent[0].currentPeriod.daysWorked == 2 && sent[0].currentPeriod.workMinutes == 1080)
        precondition(sent[0].todayIsWorkday)

        let reopened = DailyAdvice(defaults: defaults, token: { "test-token" }) { input, _ in
            sent.append(input)
            return "隔日建议。"
        }
        reopened.update(store: store, at: date(12, 18))
        precondition(reopened.state == advice.state && sent.count == 1)
        reopened.setEnabled(false, store: store, at: date(12, 19))
        reopened.setEnabled(true, store: store, at: date(12, 20))
        precondition(reopened.state == advice.state && sent.count == 1)

        precondition(store.setPrivacyPassword("test-password", confirmation: "test-password") == nil)
        precondition(store.setPrivacyMode(true) == nil)
        reopened.update(store: store, at: date(13, 10))
        precondition(reopened.state == .hidden && sent.count == 1)
        precondition(store.setPrivacyMode(false, password: "test-password") == nil)
        reopened.update(store: store, at: date(13, 11))
        await waitFor { reopened.state != .loading }
        precondition(reopened.state == .ready("隔日建议。") && sent.count == 2)
        reopened.update(store: store, at: date(14, 8))
        precondition(reopened.state == .waiting)
        reopened.update(store: store, at: date(14, 10))
        await waitFor { reopened.state != .loading }
        precondition(sent.count == 3 && !sent[2].todayIsWorkday)

        reopened.reset()
        let missing = DailyAdvice(defaults: defaults, token: { nil }) { _, _ in
            preconditionFailure("没有凭证时不应发送请求")
        }
        missing.setEnabled(true, store: store, at: date(14, 10))
        precondition(missing.state == .missingCredential)
        await testManualRefresh(store: store, defaults: defaults)
        print("每日 AI 建议的汇总、调度、缓存和隐私测试通过")
    }

    @MainActor
    private static func testManualRefresh(store: AppStore, defaults: UserDefaults) async {
        var calls = 0
        let advice = DailyAdvice(defaults: defaults, token: { "test-token" }) { _, _ in
            calls += 1
            if calls == 2 { throw DailyAdviceAPI.Rejected(retryAfter: 120) }
            return "建议 \(calls)"
        }
        let morning = date(14, 8)
        advice.setEnabled(true, store: store, at: morning)
        precondition(advice.state == .waiting)
        advice.refresh(store: store, at: morning)
        advice.refresh(store: store, at: morning)
        await waitFor { advice.state != .loading }
        precondition(calls == 1 && advice.state == .ready("建议 1"))

        advice.refresh(store: store, at: date(14, 9))
        advice.update(store: store, at: date(14, 9))
        precondition(advice.state == .loading)
        await waitFor { advice.state != .loading }
        advice.refresh(store: store, at: date(14, 9, 1))
        advice.update(store: store, at: date(14, 9, 1))
        guard case .refreshFailed(previous: "建议 1", message: _) = advice.state else {
            preconditionFailure("刷新失败时应保留上一次建议")
        }
        precondition(calls == 2)

        advice.refresh(store: store, at: date(14, 9, 3))
        await waitFor { advice.state != .loading }
        precondition(calls == 3 && advice.state == .ready("建议 3"))
        let reopened = DailyAdvice(defaults: defaults, token: { nil })
        reopened.update(store: store, at: date(14, 10))
        precondition(reopened.state == .ready("建议 3"))

        precondition(store.setPrivacyMode(true) == nil)
        advice.refresh(store: store, at: date(14, 10))
        precondition(advice.state == .hidden && calls == 3)
        precondition(store.setPrivacyMode(false, password: "test-password") == nil)
        advice.reset()
        advice.refresh(store: store, at: date(14, 10))
        precondition(advice.state == .disabled && calls == 3)
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @MainActor
    private static func waitFor(_ predicate: () -> Bool) async {
        for _ in 0..<100 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("生成测试没有及时结束")
    }
}
