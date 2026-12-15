import Foundation
import Combine

enum WorkStatus: Hashable {
    case beforeWork
    case working
    case offWork
    case restDay
    case annualLeave

    var label: String {
        switch self {
        case .beforeWork: return "还没开工"
        case .working: return "搬砖中"
        case .offWork: return "已下班"
        case .restDay: return "休息日"
        case .annualLeave: return "带薪年假"
        }
    }
}

enum WorkDisplayState: Hashable {
    case lunch
    case status(WorkStatus)
}

enum MenuBarMode: String, CaseIterable, Identifiable {
    case today, month, hourly, punchLedger, countdown, iconOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日已赚"
        case .month: return "本期已赚"
        case .hourly: return "时薪"
        case .punchLedger: return "打卡账本"
        case .countdown: return "距下班"
        case .iconOnly: return "只显示图标"
        }
    }
}

struct PersonalProfile: Equatable {
    static let defaultNickname = "牛马1号"
    static let defaultAvatar = "🐂"
    static let nicknameLimit = 24

    var nickname = Self.defaultNickname
    var avatarData: Data?

    var displayName: String {
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? Self.defaultNickname : name
    }

    var hasValidNickname: Bool { displayName.count <= Self.nicknameLimit }
}

struct AppSettings: Equatable {
    static let defaultMenuBarEmoji = "🐂"
    static let defaultLunchEmoji = "🍱"
    static let defaultOffWorkEmoji = "🏠"
    static let defaultIncomeCelebrationStep = 100.0
    static let defaultEncouragementMinutes = 25
    static let encouragementMinuteRange = 1...1440
    static let linZijinPayday = 0

    var monthlySalary = 0.0
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startMinutes = 9 * 60
    var endMinutes = 18 * 60
    var lunchEnabled = true
    var lunchStart = 12 * 60
    var lunchEnd = 13 * 60
    var payday = 10
    var menuBarMode = MenuBarMode.today
    var showEmoji = true
    var menuBarEmoji = AppSettings.defaultMenuBarEmoji
    var menuBarLunchEmoji = AppSettings.defaultLunchEmoji
    var menuBarOffWorkEmoji = AppSettings.defaultOffWorkEmoji
    var launchAtLogin = false
    var incomeCelebrationEnabled = true
    var incomeCelebrationStep = Self.defaultIncomeCelebrationStep
    var workEncouragementEnabled = false
    var encouragementMinutes = Self.defaultEncouragementMinutes
    var punchReminderEnabled = true
    var workdaySyncEnabled = false
    var payroll = PayrollSettings()
    var profile = PersonalProfile()

    enum Issue: Error {
        case salary, schedule, lunch, weekdays, payday, celebration, encouragement, emoji, payroll, nickname

        var message: String {
            switch self {
            case .salary: return "请输入大于或等于 0 的月薪。"
            case .schedule: return "请按 24 小时制填写班次，下班须晚于上班。"
            case .lunch: return "午休须在班次内，且至少留出一分钟工作时间。"
            case .weekdays: return "请至少选择一天出勤日。"
            case .payday: return "发薪日须为每月 1 至 28 号，或林子晋日。"
            case .celebration: return "请输入至少 1 元的整数礼炮间隔。"
            case .encouragement: return "加油间隔须为 1 至 1440 分钟的整数。"
            case .emoji: return "请输入一个 Emoji，例如 🐂 或 🐱。"
            case .payroll: return "请检查缴费和个税参数。基数下限须小于等于上限，房贷利息和房租扣除只能选一项。"
            case .nickname: return "昵称最多 \(PersonalProfile.nicknameLimit) 个字符。"
            }
        }
    }

    var issue: Issue? {
        if !profile.hasValidNickname { return .nickname }
        if !Payroll.validAmount(monthlySalary) { return .salary }
        if !(0..<1440).contains(startMinutes) || !(0..<1440).contains(endMinutes) || endMinutes <= startMinutes {
            return .schedule
        }
        if lunchEnabled && (lunchStart < startMinutes || lunchEnd > endMinutes || lunchEnd <= lunchStart
                            || lunchEnd - lunchStart >= endMinutes - startMinutes) {
            return .lunch
        }
        if weekdays.isEmpty || !weekdays.allSatisfy({ (1...7).contains($0) }) { return .weekdays }
        if payday != Self.linZijinPayday && !(1...28).contains(payday) { return .payday }
        if [menuBarEmoji, menuBarLunchEmoji, menuBarOffWorkEmoji].contains(where: { Self.normalizedEmoji($0) == nil }) {
            return .emoji
        }
        if !payroll.isValid { return .payroll }
        if incomeCelebrationEnabled && !Self.validIncomeCelebrationStep(incomeCelebrationStep) {
            return .celebration
        }
        if !Self.encouragementMinuteRange.contains(encouragementMinutes) { return .encouragement }
        return nil
    }

    static func validIncomeCelebrationStep(_ step: Double) -> Bool {
        step >= 1 && step == step.rounded(.towardZero) && (step * 100).isFinite
    }

    static func normalizedEmoji(_ input: String) -> String? {
        let emoji = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard emoji.count == 1, let base = emoji.unicodeScalars.first, base.properties.isEmoji else { return nil }
        let scalars = emoji.unicodeScalars
        if scalars.count == 1 {
            if base.properties.isEmojiPresentation { return emoji }
            return base.isASCII ? nil : emoji + "\u{FE0F}"
        }
        if base.isASCII {
            return scalars.last?.value == 0x20E3 ? String(base) + "\u{FE0F}\u{20E3}" : nil
        }
        return scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) ? emoji : nil
    }

    static func leadingEmoji(in title: String) -> Character? {
        guard let first = title.first, normalizedEmoji(String(first)) != nil else { return nil }
        return first
    }

    var dailyWorkSeconds: Double {
        let lunch = lunchEnabled ? max(0, min(lunchEnd, endMinutes) - max(lunchStart, startMinutes)) : 0
        return Double(max(1, endMinutes - startMinutes - lunch)) * 60
    }

    func changesIncome(from previous: AppSettings) -> Bool {
        monthlySalary != previous.monthlySalary || weekdays != previous.weekdays
            || startMinutes != previous.startMinutes || endMinutes != previous.endMinutes
            || lunchEnabled != previous.lunchEnabled || lunchStart != previous.lunchStart || lunchEnd != previous.lunchEnd
            || workdaySyncEnabled != previous.workdaySyncEnabled
    }
}

/// 每秒的心跳，单独拎出来，避免设置窗口跟着一起重绘
final class TickClock: ObservableObject {
    @Published var tick: Int = 0
    @Published var dashboardVisible = false
    func bump() { tick &+= 1 }
}

private struct MeetingTimer: Codable {
    var startedAt: Date?
    private var completedSecondsByDay: [String: TimeInterval] = [:]

    private enum CodingKeys: String, CodingKey { case startedAt, completedSecondsByDay }
    private enum LegacyKeys: String, CodingKey { case completedDay, completedSeconds }

    init() {}

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try data.decodeIfPresent(Date.self, forKey: .startedAt)
        if let history = try data.decodeIfPresent([String: TimeInterval].self, forKey: .completedSecondsByDay) {
            completedSecondsByDay = history
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            if let day = try legacy.decodeIfPresent(String.self, forKey: .completedDay),
               let seconds = try legacy.decodeIfPresent(TimeInterval.self, forKey: .completedSeconds), seconds > 0 {
                completedSecondsByDay[day] = seconds
            }
        }
    }

    func seconds(on day: Date, through date: Date, calendar: Calendar) -> TimeInterval {
        let completed = completedSecondsByDay[AppStore.dayKey(day, calendar: calendar), default: 0]
        guard let startedAt, let interval = calendar.dateInterval(of: .day, for: day) else { return completed }
        let start = max(startedAt, interval.start)
        let end = min(date, interval.end)
        return completed + max(0, end.timeIntervalSince(start))
    }

    mutating func stop(at date: Date, calendar: Calendar) {
        guard var start = startedAt else { return }
        while start < date, let day = calendar.dateInterval(of: .day, for: start), day.end > start {
            let end = min(date, day.end)
            completedSecondsByDay[AppStore.dayKey(start, calendar: calendar), default: 0] += end.timeIntervalSince(start)
            start = end
        }
        startedAt = nil
    }
}

final class AppStore: ObservableObject {

    static let weekdaySymbols = ["日", "一", "二", "三", "四", "五", "六"]
    // 3.1.6xq 升级时采用新的默认头像，用户随后选的头像保存到新键。
    private static let profileAvatarKey = "profileAvatarV3"

    private let defaults: UserDefaults
    private(set) var incomeSettingsRevision = 0
    private let fetchWorkdayYear: (Int) async -> WorkdayYearResult

    // MARK: - 可配置项（会持久化）

    @Published private(set) var settings: AppSettings {
        didSet {
            guard oldValue != settings else { return }
            persistSettings()
            if settings.changesIncome(from: oldValue) { incomeSettingsRevision &+= 1 }
            if settings.workdaySyncEnabled != oldValue.workdaySyncEnabled { updateWorkdaySyncPreference() }
        }
    }

    var monthlySalary: Double { get { settings.monthlySalary } set { settings.monthlySalary = newValue } }
    var weekdays: Set<Int> { get { settings.weekdays } set { settings.weekdays = newValue } }
    var startMinutes: Int { get { settings.startMinutes } set { settings.startMinutes = newValue } }
    var endMinutes: Int { get { settings.endMinutes } set { settings.endMinutes = newValue } }
    var lunchEnabled: Bool { get { settings.lunchEnabled } set { settings.lunchEnabled = newValue } }
    var lunchStart: Int { get { settings.lunchStart } set { settings.lunchStart = newValue } }
    var lunchEnd: Int { get { settings.lunchEnd } set { settings.lunchEnd = newValue } }
    var payday: Int { get { settings.payday } set { settings.payday = newValue } }
    var menuBarMode: MenuBarMode { get { settings.menuBarMode } set { settings.menuBarMode = newValue } }
    var showEmoji: Bool { settings.showEmoji }
    var incomeCelebrationEnabled: Bool { get { settings.incomeCelebrationEnabled } set { settings.incomeCelebrationEnabled = newValue } }
    var incomeCelebrationStep: Double { get { settings.incomeCelebrationStep } set { settings.incomeCelebrationStep = newValue } }
    var workdaySyncEnabled: Bool { settings.workdaySyncEnabled }
    @Published private(set) var isWorkdaySyncing = false
    @Published private(set) var workdaySyncError: String?
    @Published private(set) var workdayYears: [WorkdayYear]

    // MARK: - 运行时状态

    @Published private(set) var privacyMode: Bool { didSet { defaults.set(privacyMode, forKey: "privacyMode") } }
    @Published private var privacyPassword: PrivacyPassword?
    var hasPrivacyPassword: Bool { privacyPassword != nil }
    @Published private(set) var incomeBasis: IncomeBasis {
        didSet { defaults.set(incomeBasis.rawValue, forKey: "incomeBasis") }
    }
    @Published var moyuRunning: Bool { didSet { defaults.set(moyuRunning, forKey: "moyuRunning") } }
    @Published var moyuSeconds: Double { didSet { defaults.set(moyuSeconds, forKey: "moyu." + lastDayKey) } }
    @Published private var meetingTimer: MeetingTimer
    private static let meetingTimerKey = "meetingTimerV1"
    @Published private(set) var workExpenses: WorkExpenseLedger
    private(set) var workExpensesUnavailable: Bool
    private static let workExpensesKey = "workExpensesV1"
    @Published private(set) var punchLedger: PunchLedger
    private(set) var punchLedgerUnavailable: Bool
    private static let punchLedgerKey = "punchLedgerV1"

    private var currentDate: Date
    var now: Date { currentDate }

    private var lastDayKey: String
    private var workdayOverrides: [String: Bool] {
        didSet { if oldValue != workdayOverrides { incomeSettingsRevision &+= 1 } }
    }
    private var workdaySyncTask: Task<Void, Never>?
    private var workdaySyncToken = UUID()

    init(defaults d: UserDefaults = .standard, now: Date = Date(),
         fetchWorkdayYear: @escaping (Int) async -> WorkdayYearResult = WorkdayCalendarClient.fetchYear) {
        defaults = d
        currentDate = now
        self.fetchWorkdayYear = fetchWorkdayYear
        let storedPayroll = d.data(forKey: "payrollSettingsV1")
            .flatMap { try? JSONDecoder().decode(PayrollSettings.self, from: $0) }
        let storedLedger = d.data(forKey: Self.punchLedgerKey)
        let decodedLedger = storedLedger.flatMap { try? JSONDecoder().decode(PunchLedger.self, from: $0) }
        let storedEncouragementMinutes = d.integer(forKey: "encouragementMinutes")
        let storedCelebrationStep = d.object(forKey: "incomeCelebrationStep") as? Double
        let wholeCelebrationStep = storedCelebrationStep.flatMap { stored -> Double? in
            let step = stored.rounded(.up)
            return AppSettings.validIncomeCelebrationStep(step) ? step : nil
        }

        let loadedSettings = AppSettings(
            monthlySalary: d.object(forKey: "salary") as? Double ?? 0,
            weekdays: AppStore.readWeekdays(d.object(forKey: "weekdays")),
            startMinutes: d.object(forKey: "start") as? Int ?? 9 * 60,
            endMinutes: d.object(forKey: "end") as? Int ?? 18 * 60,
            lunchEnabled: d.object(forKey: "lunchEnabled") as? Bool ?? true,
            lunchStart: d.object(forKey: "lunchStart") as? Int ?? 12 * 60,
            lunchEnd: d.object(forKey: "lunchEnd") as? Int ?? 13 * 60,
            payday: d.object(forKey: "payday") as? Int ?? 10,
            menuBarMode: MenuBarMode(rawValue: d.string(forKey: "menuBarMode") ?? "") ?? .today,
            showEmoji: d.object(forKey: "showEmoji") as? Bool ?? true,
            menuBarEmoji: AppSettings.normalizedEmoji(d.string(forKey: "menuBarEmoji") ?? "") ?? AppSettings.defaultMenuBarEmoji,
            menuBarLunchEmoji: AppSettings.normalizedEmoji(d.string(forKey: "menuBarLunchEmoji") ?? "") ?? AppSettings.defaultLunchEmoji,
            menuBarOffWorkEmoji: AppSettings.normalizedEmoji(d.string(forKey: "menuBarOffWorkEmoji") ?? "") ?? AppSettings.defaultOffWorkEmoji,
            launchAtLogin: d.object(forKey: "launchAtLogin") as? Bool ?? false,
            incomeCelebrationEnabled: d.object(forKey: "incomeCelebrationEnabled") as? Bool ?? true,
            incomeCelebrationStep: wholeCelebrationStep ?? AppSettings.defaultIncomeCelebrationStep,
            workEncouragementEnabled: d.bool(forKey: "workEncouragementEnabled"),
            encouragementMinutes: AppSettings.encouragementMinuteRange.contains(storedEncouragementMinutes)
                ? storedEncouragementMinutes : AppSettings.defaultEncouragementMinutes,
            punchReminderEnabled: d.object(forKey: "punchReminderEnabled") as? Bool ?? true,
            workdaySyncEnabled: d.bool(forKey: "workdaySyncEnabled"),
            payroll: storedPayroll.flatMap { $0.isValid ? $0 : nil } ?? PayrollSettings(),
            profile: PersonalProfile(nickname: d.string(forKey: "profileNickname") ?? PersonalProfile.defaultNickname,
                                     avatarData: d.data(forKey: Self.profileAvatarKey))
        )
        settings = loadedSettings
        var loadedLedger = decodedLedger ?? PunchLedger()
        let upgraded = loadedLedger.upgradeUnsettledDays(at: now)
        let rescheduled = Self.synchronizeOpenPunchSchedule(in: &loadedLedger, with: loadedSettings)
        let settledAtMidnight = loadedLedger.settleAtMidnight(ifDueAt: now)
        if (upgraded || rescheduled || settledAtMidnight), let data = try? JSONEncoder().encode(loadedLedger) {
            d.set(data, forKey: Self.punchLedgerKey)
        }
        punchLedger = loadedLedger
        punchLedgerUnavailable = storedLedger != nil && decodedLedger == nil
        privacyMode = d.object(forKey: "privacyMode") as? Bool ?? false
        privacyPassword = d.data(forKey: "privacyPasswordV1")
            .flatMap { try? JSONDecoder().decode(PrivacyPassword.self, from: $0) }
            .flatMap { $0.isValid ? $0 : nil }
        incomeBasis = IncomeBasis(rawValue: d.string(forKey: "incomeBasis") ?? "") ?? .gross
        if settledAtMidnight {
            moyuRunning = false
            d.set(false, forKey: "moyuRunning")
        } else if let active = loadedLedger.active, active.tracksOvertimeCost == true {
            moyuRunning = active.isMoyuRunning
        } else {
            moyuRunning = d.bool(forKey: "moyuRunning")
        }

        let cachedData = d.data(forKey: "workdayCalendar")
        let cached = cachedData.flatMap { try? JSONDecoder().decode([WorkdayYear].self, from: $0) } ?? []
        let validYears = cached.filter { $0.isValid(for: $0.year) }
        workdayYears = validYears
        workdayOverrides = AppStore.makeWorkdayOverrides(validYears)

        let today = AppStore.dayKey(now)
        lastDayKey = today
        moyuSeconds = d.double(forKey: "moyu." + today)
        meetingTimer = d.data(forKey: Self.meetingTimerKey)
            .flatMap { try? JSONDecoder().decode(MeetingTimer.self, from: $0) } ?? MeetingTimer()
        let storedExpenses = d.data(forKey: Self.workExpensesKey)
        let decodedExpenses = storedExpenses.flatMap { try? JSONDecoder().decode(WorkExpenseLedger.self, from: $0) }
        workExpenses = decodedExpenses ?? WorkExpenseLedger()
        workExpensesUnavailable = storedExpenses != nil && decodedExpenses == nil
    }

    func setPrivacyPassword(_ password: String, confirmation: String, currentPassword: String? = nil) -> PrivacyPasswordIssue? {
        if let privacyPassword, !privacyPassword.matches(currentPassword ?? "") { return .incorrect }
        guard PrivacyPassword.accepts(password) else { return .invalidLength }
        guard password.utf8.elementsEqual(confirmation.utf8) else { return .mismatch }
        guard let credential = PrivacyPassword(password), let data = try? JSONEncoder().encode(credential)
        else { return .unavailable }
        defaults.set(data, forKey: "privacyPasswordV1")
        privacyPassword = credential
        return nil
    }

    func setPrivacyMode(_ enabled: Bool, password: String? = nil) -> PrivacyPasswordIssue? {
        guard privacyMode != enabled else { return nil }
        guard let privacyPassword else { return .required }
        if !enabled && !privacyPassword.matches(password ?? "") { return .incorrect }
        privacyMode = enabled
        return nil
    }

    @discardableResult
    func applySettings(_ candidate: AppSettings) -> AppSettings.Issue? {
        var resolved = candidate
        guard let emoji = AppSettings.normalizedEmoji(candidate.menuBarEmoji),
              let lunchEmoji = AppSettings.normalizedEmoji(candidate.menuBarLunchEmoji),
              let offWorkEmoji = AppSettings.normalizedEmoji(candidate.menuBarOffWorkEmoji) else { return .emoji }
        resolved.menuBarEmoji = emoji
        resolved.menuBarLunchEmoji = lunchEmoji
        resolved.menuBarOffWorkEmoji = offWorkEmoji
        resolved.profile.nickname = resolved.profile.displayName
        if let issue = resolved.issue { return issue }
        if settings != resolved {
            _ = settlePunchIfDue(at: now)
            settings = resolved
            var ledger = punchLedger
            if Self.synchronizeOpenPunchSchedule(in: &ledger, with: resolved) {
                _ = savePunchLedger(ledger)
            }
        }
        return nil
    }

    private func persistSettings() {
        defaults.set(hasConfiguredIncome || isConfigured, forKey: "hasConfiguredIncome")
        defaults.set(settings.monthlySalary, forKey: "salary")
        defaults.set(settings.weekdays.sorted(), forKey: "weekdays")
        defaults.set(settings.startMinutes, forKey: "start")
        defaults.set(settings.endMinutes, forKey: "end")
        defaults.set(settings.lunchEnabled, forKey: "lunchEnabled")
        defaults.set(settings.lunchStart, forKey: "lunchStart")
        defaults.set(settings.lunchEnd, forKey: "lunchEnd")
        defaults.set(settings.payday, forKey: "payday")
        defaults.set(settings.menuBarMode.rawValue, forKey: "menuBarMode")
        defaults.set(settings.showEmoji, forKey: "showEmoji")
        defaults.set(settings.menuBarEmoji, forKey: "menuBarEmoji")
        defaults.set(settings.menuBarLunchEmoji, forKey: "menuBarLunchEmoji")
        defaults.set(settings.menuBarOffWorkEmoji, forKey: "menuBarOffWorkEmoji")
        defaults.set(settings.launchAtLogin, forKey: "launchAtLogin")
        defaults.set(settings.incomeCelebrationEnabled, forKey: "incomeCelebrationEnabled")
        defaults.set(settings.incomeCelebrationStep, forKey: "incomeCelebrationStep")
        defaults.set(settings.workEncouragementEnabled, forKey: "workEncouragementEnabled")
        defaults.set(settings.encouragementMinutes, forKey: "encouragementMinutes")
        defaults.set(settings.punchReminderEnabled, forKey: "punchReminderEnabled")
        defaults.set(settings.workdaySyncEnabled, forKey: "workdaySyncEnabled")
        defaults.set(settings.profile.nickname, forKey: "profileNickname")
        defaults.set(settings.profile.avatarData, forKey: Self.profileAvatarKey)
        if let data = try? JSONEncoder().encode(settings.payroll) {
            defaults.set(data, forKey: "payrollSettingsV1")
        }
    }

    // MARK: - 工作日同步

    var workdaySyncStatus: String {
        if isWorkdaySyncing { return "正在同步节假日和调休…" }
        if let workdaySyncError { return workdaySyncError }
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let cachedYears = Set(workdayYears.map(\.year))
        if cachedYears.contains(year) && cachedYears.contains(year + 1) {
            return "已同步 \(year)–\(year + 1) 年"
        }
        if cachedYears.contains(year) {
            return "\(year) 年已同步，\(year + 1) 年数据暂不可用"
        }
        return "暂无本年数据，按每周出勤日计算"
    }

    func setWorkdaySyncEnabled(_ enabled: Bool) {
        guard enabled != workdaySyncEnabled else { return }
        settings.workdaySyncEnabled = enabled
    }

    private func updateWorkdaySyncPreference() {
        workdaySyncError = nil
        if workdaySyncEnabled {
            syncWorkdays()
        } else {
            workdaySyncToken = UUID()
            workdaySyncTask?.cancel()
            workdaySyncTask = nil
            isWorkdaySyncing = false
            if status == .restDay && punchMoyuShift == nil && moyuRunning { moyuRunning = false }
        }
    }

    /// 启动时和跨日时检查；已开启的同步每七天自动更新一次。
    func updateWorkdaysIfNeeded() {
        guard workdaySyncEnabled, !isWorkdaySyncing else { return }
        let calendar = Calendar(identifier: .gregorian)
        if let last = defaults.object(forKey: "workdayCalendarLastAttempt") as? Date {
            let elapsed = now.timeIntervalSince(last)
            if elapsed >= 0, elapsed < 7 * 24 * 60 * 60,
               calendar.component(.year, from: last) == calendar.component(.year, from: now) {
                return
            }
        }
        syncWorkdays()
    }

    func syncWorkdays() {
        guard workdaySyncEnabled, !isWorkdaySyncing else { return }
        isWorkdaySyncing = true
        workdaySyncError = nil
        defaults.set(now, forKey: "workdayCalendarLastAttempt")
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let fetch = fetchWorkdayYear
        let token = UUID()
        workdaySyncToken = token

        workdaySyncTask = Task { @MainActor [weak self] in
            async let current = fetch(year)
            async let next = fetch(year + 1)
            let results = await [current, next]
            guard let self, !Task.isCancelled, self.workdaySyncToken == token,
                  self.workdaySyncEnabled else { return }

            var years = Dictionary(self.workdayYears.map { ($0.year, $0) }, uniquingKeysWith: { _, newer in newer })
            var failed = false
            for (index, result) in results.enumerated() {
                switch result {
                case .available(let data) where data.isValid(for: year + index):
                    years[data.year] = data
                case .unavailable:
                    break
                default:
                    failed = true
                }
            }
            let updated = years.values.sorted { $0.year < $1.year }
            self.workdayOverrides = AppStore.makeWorkdayOverrides(updated)
            self.workdayYears = updated
            if let encoded = try? JSONEncoder().encode(updated) {
                self.defaults.set(encoded, forKey: "workdayCalendar")
            }
            if failed {
                let hasCurrent = years[year] != nil
                if hasCurrent && years[year + 1] == nil {
                    self.workdaySyncError = "部分更新失败 · \(year + 1) 年未覆盖"
                } else if hasCurrent {
                    self.workdaySyncError = "更新失败，继续使用本地日历"
                } else {
                    self.workdaySyncError = "同步失败，本年按每周出勤日计算"
                }
            }
            self.isWorkdaySyncing = false
            self.workdaySyncTask = nil
            if self.status == .restDay && self.punchMoyuShift == nil && self.moyuRunning { self.moyuRunning = false }
        }
    }

    private static func makeWorkdayOverrides(_ years: [WorkdayYear]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        // 后一年通知可能包含上一年 12 月的日期，优先采用较新的通知。
        for year in years.sorted(by: { $0.year < $1.year }) {
            for day in year.days { result[day.date] = !day.isOffDay }
        }
        return result
    }

    private static func workdayKey(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    // MARK: - 心跳

    func refresh(at date: Date = Date()) {
        currentDate = date
        _ = settlePunchIfDue(at: date)
        let day = AppStore.dayKey(currentDate)
        if day != lastDayKey {
            lastDayKey = day
            moyuSeconds = defaults.double(forKey: "moyu." + day)
            if punchMoyuShift == nil { moyuRunning = false }
            updateWorkdaysIfNeeded()
        }
        if moyuRunning && !isMoyuLunch(at: date) && canStartMoyu(at: date) {
            moyuSeconds += 1
        }
    }

    // MARK: - 基础换算

    /// 同步仅调整公告列出的假日和补班，其余日期按每周出勤设置计算。
    func isWorkday(_ date: Date, weekdays: Set<Int>? = nil, syncEnabled: Bool? = nil,
                   calendar: Calendar = .current) -> Bool {
        if syncEnabled ?? workdaySyncEnabled,
           let override = workdayOverrides[AppStore.workdayKey(date, timeZone: calendar.timeZone)] {
            return override
        }
        return (weekdays ?? self.weekdays).contains(calendar.component(.weekday, from: date))
    }

    var isConfigured: Bool { monthlySalary > 0 }

    var hasConfiguredIncome: Bool {
        defaults.object(forKey: "hasConfiguredIncome") as? Bool ?? (defaults.object(forKey: "salary") != nil)
    }

    var shouldShowWelcome: Bool {
        !defaults.bool(forKey: "hasShownWelcome") && defaults.object(forKey: "salary") == nil
    }

    func markWelcomeShown() {
        defaults.set(true, forKey: "hasShownWelcome")
    }

    var workdaysThisMonth: Int { workdaysThisMonth(for: settings) }

    func workdaysThisMonth(for candidate: AppSettings) -> Int {
        workdays(inMonthOf: now, settings: candidate, calendar: .current)
    }

    private func workdays(inMonthOf date: Date, settings candidate: AppSettings, calendar c: Calendar) -> Int {
        guard let range = c.range(of: .day, in: .month, for: date) else { return 0 }
        var comps = c.dateComponents([.year, .month], from: date)
        var count = 0
        for day in range {
            comps.day = day
            guard let date = c.date(from: comps) else { continue }
            if isWorkday(date, weekdays: candidate.weekdays, syncEnabled: candidate.workdaySyncEnabled, calendar: c) {
                count += 1
            }
        }
        return count
    }

    /// 日薪 = 税前月薪 ÷ 本月应出勤天数
    var dayRate: Double {
        let workdays = workdaysThisMonth
        guard isConfigured, workdays > 0 else { return 0 }
        return monthlySalary / Double(workdays)
    }

    /// 班次是否有效（下班必须晚于上班）
    var isScheduleValid: Bool { endMinutes > startMinutes }

    /// 每天真正在干活的总秒数（已扣除午休）
    var dailyWorkSeconds: Double { settings.dailyWorkSeconds }

    var perSecond: Double {
        guard isScheduleValid else { return 0 }
        return dayRate / dailyWorkSeconds
    }
    var hourlyRate: Double { perSecond * 3600 }

    // MARK: - 打卡账本

    func scheduledPunchReminder(at date: Date) -> PunchReminder? {
        let minutes = Self.minuteOfDay(date)
        guard minutes >= startMinutes else { return nil }
        let kind: PunchReminder.Kind = minutes >= endMinutes ? .clockOut : .clockIn
        let scheduledMinutes = kind == .clockIn ? startMinutes : endMinutes

        let reminder = PunchReminder(kind: kind, day: Self.dayKey(date), minutes: scheduledMinutes,
                                    shiftStart: punchLedger.active?.start)
        guard defaults.string(forKey: reminder.defaultsKey) != reminder.day,
              canUsePunchReminder(reminder, at: date) else { return nil }
        return reminder
    }

    func canUsePunchReminder(_ reminder: PunchReminder, at date: Date) -> Bool {
        let minutes = Self.minuteOfDay(date)
        guard settings.punchReminderEnabled, isConfigured, isScheduleValid, !punchLedgerUnavailable,
              reminder.day == Self.dayKey(date), isWorkday(date), minutes >= reminder.minutes else { return false }

        switch reminder.kind {
        case .clockIn:
            let day = punchLedger.calendar.startOfDay(for: date)
            let latestEnd = punchLedger.shifts.last?.end ?? .distantPast
            return reminder.minutes == startMinutes && minutes < endMinutes && latestEnd <= date
                && punchLedger.active == nil && !punchLedger.isDayClosed(day) && punchLedger.annualLeave(on: day) == nil
        case .clockOut:
            guard let shift = punchLedger.active, shift.start == reminder.shiftStart,
                  punchLedger.calendar.isDate(shift.day, inSameDayAs: date) else { return false }
            return reminder.minutes == endMinutes && shift.start < date && !shift.needsCorrection(at: date)
        }
    }

    func markPunchReminderShown(_ reminder: PunchReminder) {
        defaults.set(reminder.day, forKey: reminder.defaultsKey)
    }

    func remainingTargetWorkDuration(at date: Date, dailyTotals: PunchTotals? = nil) -> TimeInterval? {
        guard let active = punchLedger.active, !active.needsCorrection(at: date) else { return nil }
        let daily = dailyTotals ?? punchLedger.totals(for: active.day, through: date)
        let target = active.normalSeconds.flatMap { $0 > 0 ? $0 : nil }
            ?? daily.normalSeconds.flatMap { $0 > 0 ? $0 : nil }
            ?? dailyWorkSeconds
        return max(0, target - daily.workedSeconds)
    }

    private static func punchSchedule(on day: Date, calendar: Calendar, settings: AppSettings)
        -> (scheduled: DateInterval?, lunch: DateInterval?) {
        func interval(from start: Int, to end: Int) -> DateInterval? {
            guard let first = calendar.date(bySettingHour: start / 60, minute: start % 60, second: 0, of: day),
                  let last = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: day),
                  first < last else { return nil }
            return DateInterval(start: first, end: last)
        }

        let scheduled = interval(from: settings.startMinutes, to: settings.endMinutes)
        let lunch = scheduled != nil && settings.lunchEnabled
            ? interval(from: settings.lunchStart, to: settings.lunchEnd) : nil
        return (scheduled, lunch)
    }

    private static func synchronizeOpenPunchSchedule(in ledger: inout PunchLedger, with settings: AppSettings) -> Bool {
        guard var shift = ledger.active, shift.accruesByHour == true,
              shift.overtimeContinuation != true,
              let previousSeconds = shift.normalSeconds, previousSeconds > 0, settings.issue == nil else { return false }
        let schedule = punchSchedule(on: shift.day, calendar: ledger.calendar, settings: settings)
        let newSeconds = settings.dailyWorkSeconds
        guard newSeconds != previousSeconds || schedule.scheduled != shift.scheduled || schedule.lunch != shift.lunch else {
            return false
        }

        // 修改班次只换算正常工时和对应时薪，保留打卡时锁定的日薪。
        let scale = previousSeconds / newSeconds
        shift.scheduled = schedule.scheduled
        shift.lunch = schedule.lunch
        shift.normalSeconds = newSeconds
        shift.grossPerSecond *= scale
        shift.takeHomePerSecond = shift.takeHomePerSecond.map { $0 * scale }
        ledger.shifts[ledger.shifts.count - 1] = shift
        return true
    }

    func clockIn(at date: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        if let issue = settlePunchIfDue(at: date) { return issue }
        guard punchLedger.active == nil else { return .alreadyClockedIn }
        guard isConfigured else { return .salary }
        if let previousEnd = punchLedger.shifts.last?.end, date < previousEnd { return .invalidTime }

        var ledger = punchLedger
        if ledger.timeZoneIdentifier == nil { ledger.timeZoneIdentifier = TimeZone.current.identifier }
        let calendar = ledger.calendar
        let day = calendar.startOfDay(for: date)
        guard ledger.annualLeave(on: day) == nil else { return .paidAnnualLeave }
        guard !ledger.isDayClosed(day) else { return .dayAlreadyClosed }
        guard var shift = newPunchShift(start: date, day: day, calendar: calendar) else { return .salary }
        if moyuRunning { shift.startMoyu(at: date) }
        ledger.shifts.append(shift)
        return savePunchLedger(ledger)
    }

    func backfillPunch(on day: Date, start: Date, end: Date, now: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }

        var ledger = punchLedger
        if ledger.timeZoneIdentifier == nil { ledger.timeZoneIdentifier = TimeZone.current.identifier }
        let calendar = ledger.calendar
        if let issue = closedPunchTimeIssue(on: day, start: start, end: end, now: now, calendar: calendar) { return issue }
        guard !ledger.overlapsAnnualLeave(start: start, end: end) else { return .paidAnnualLeave }
        guard !ledger.hasPunches(on: day) else { return .backfillDayHasPunches }

        let index = ledger.shifts.firstIndex(where: { $0.start >= start }) ?? ledger.shifts.endIndex
        if index > 0 {
            guard let previousEnd = ledger.shifts[index - 1].end, previousEnd <= start else { return .punchOverlap }
        }
        if index < ledger.shifts.endIndex, end > ledger.shifts[index].start { return .punchOverlap }
        guard var shift = newPunchShift(start: start, day: day, calendar: calendar) else { return .salary }
        shift.settle(at: end, method: .manual)
        shift.isBackfilled = true
        ledger.shifts.insert(shift, at: index)
        return savePunchLedger(ledger)
    }

    func cancelBackfill(_ original: PunchShift) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        var ledger = punchLedger
        guard let end = original.end,
              let index = ledger.shifts.firstIndex(where: {
                  $0.isBackfilled == true && $0.day == original.day && $0.start == original.start && $0.end == end
              }) else { return .closedPunchChanged }
        ledger.shifts.remove(at: index)
        if ledger.shifts.isEmpty && ledger.annualLeaves == nil { ledger.timeZoneIdentifier = nil }
        return savePunchLedger(ledger)
    }

    private func newPunchShift(start: Date, day: Date, calendar: Calendar) -> PunchShift? {
        let workdays = workdays(inMonthOf: day, settings: settings, calendar: calendar)
        guard isConfigured, settings.issue == nil, workdays > 0 else { return nil }

        let schedule = Self.punchSchedule(on: day, calendar: calendar, settings: settings)
        let monthlyWorkSeconds = Double(workdays) * dailyWorkSeconds
        let month = calendar.component(.month, from: day)
        let year = calendar.component(.year, from: day)
        let takeHomePerSecond = settings.payroll.enabled
            ? Payroll.estimate(gross: monthlySalary, settings: settings.payroll,
                               year: year, month: month).takeHome / monthlyWorkSeconds : nil
        let period = payCycle(containing: day, payday: payday, calendar: calendar)
        return PunchShift(start: start, day: day, period: period, scheduled: schedule.scheduled, lunch: schedule.lunch,
                               grossPerSecond: monthlySalary / monthlyWorkSeconds,
                               takeHomePerSecond: takeHomePerSecond, normalSeconds: dailyWorkSeconds,
                               accruesByHour: true, tracksOvertimeCost: true)
    }

    func setPaidAnnualLeave(on day: Date, enabled: Bool) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        var ledger = punchLedger
        var leaves = ledger.annualLeaves ?? []
        if enabled {
            if ledger.annualLeave(on: day) != nil { return nil }
            let calendar = ledger.calendar
            guard let interval = calendar.dateInterval(of: .day, for: day), interval.start == day,
                  isWorkday(day, calendar: calendar) else { return .annualLeaveNeedsWorkday }
            if ledger.shifts.contains(where: { shift in
                if shift.day == day { return true }
                let end = shift.end ?? calendar.dateInterval(of: .day, for: shift.day)?.end ?? shift.latestEnd
                return shift.start < interval.end && end > day
            }) { return .backfillDayHasPunches }
            guard let basis = newPunchShift(start: day, day: day, calendar: calendar),
                  let seconds = basis.normalSeconds else { return .salary }
            if ledger.timeZoneIdentifier == nil { ledger.timeZoneIdentifier = calendar.timeZone.identifier }
            leaves.append(PaidAnnualLeave(day: day, gross: basis.grossPerSecond * seconds,
                                          takeHome: basis.takeHomePerSecond.map { $0 * seconds }))
        } else {
            leaves.removeAll { $0.day == day }
        }
        ledger.annualLeaves = leaves.isEmpty ? nil : leaves
        return savePunchLedger(ledger)
    }

    func resumePunchOvertime(at date: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        if let issue = settlePunchIfDue(at: date) { return issue }
        guard punchLedger.active == nil else { return .alreadyClockedIn }

        var ledger = punchLedger
        guard var shift = ledger.shifts.last, let end = shift.end,
              ledger.calendar.isDate(shift.day, inSameDayAs: date) else { return .noSettledPunchToday }
        guard date >= end else { return .invalidTime }
        shift.start = date
        shift.end = nil
        shift.normalSeconds = 0
        shift.accruesByHour = true
        shift.tracksOvertimeCost = true
        shift.moyuSessions = nil
        shift.manualMoyuSeconds = nil
        shift.settlement = nil
        shift.overtimeContinuation = true
        shift.isBackfilled = nil
        if moyuRunning { shift.startMoyu(at: date) }
        ledger.shifts.append(shift)
        let issue = savePunchLedger(ledger)
        if issue == nil { currentDate = date }
        return issue
    }

    func punchStartEditRange(at now: Date = Date()) -> ClosedRange<Date>? {
        guard let active = punchLedger.active,
              let day = punchLedger.calendar.dateInterval(of: .day, for: active.day) else { return nil }
        let previousEnd = punchLedger.shifts.dropLast().last?.end ?? day.start
        let earliest = max(day.start, previousEnd, now.addingTimeInterval(-PunchShift.maximumDuration))
        let latest = min(now, day.end.addingTimeInterval(-1))
        return earliest <= latest ? earliest...latest : nil
    }

    func editPunchStart(_ start: Date, from original: Date, now: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        if let issue = settlePunchIfDue(at: now) { return issue }
        guard punchLedger.active?.start == original else { return .noOpenShift }
        guard punchStartEditRange(at: now)?.contains(start) == true else { return .invalidStartTime }
        var ledger = punchLedger
        ledger.shifts[ledger.shifts.count - 1].start = start
        let issue = savePunchLedger(ledger)
        if issue == nil { currentDate = now }
        return issue
    }

    func editClosedPunch(_ original: PunchShift, start: Date, end: Date, now: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }

        var ledger = punchLedger
        guard let originalEnd = original.end,
              let index = ledger.shifts.firstIndex(where: {
                  $0.start == original.start && $0.end == originalEnd && $0.day == original.day
              }) else { return .closedPunchChanged }
        if let issue = closedPunchTimeIssue(on: original.day, start: start, end: end, now: now, calendar: ledger.calendar) {
            return issue
        }
        guard !ledger.overlapsAnnualLeave(start: start, end: end) else { return .paidAnnualLeave }
        if index > 0, let previousEnd = ledger.shifts[index - 1].end, start < previousEnd { return .punchOverlap }
        if index + 1 < ledger.shifts.count, end > ledger.shifts[index + 1].start { return .punchOverlap }
        if start == original.start && end == originalEnd { return nil }

        ledger.shifts[index].start = start
        ledger.shifts[index].end = end
        if end != originalEnd && ledger.shifts[index].settlement == .midnight {
            ledger.shifts[index].settlement = .manual
        }
        let issue = savePunchLedger(ledger)
        if issue == nil { currentDate = now }
        return issue
    }

    private func closedPunchTimeIssue(on day: Date, start: Date, end: Date, now: Date, calendar: Calendar) -> PunchIssue? {
        guard calendar.startOfDay(for: start) == day else { return .closedPunchStartDay }
        guard end > start else { return .closedPunchEndBeforeStart }
        guard end <= now else { return .closedPunchEndInFuture }
        guard end.timeIntervalSince(start) <= PunchShift.maximumDuration else { return .closedPunchTooLong }
        return nil
    }

    func clockOut(at date: Date = Date()) -> PunchIssue? {
        closePunchShift(at: date, now: date)
    }

    func closePunchShift(at date: Date, now: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        if let issue = settlePunchIfDue(at: now) { return issue }
        guard let active = punchLedger.active else { return .noOpenShift }
        guard date > active.start, date <= min(now, active.latestEnd) else { return .invalidTime }
        var ledger = punchLedger
        let last = ledger.shifts.count - 1
        ledger.shifts[last].settle(at: date, method: .manual)
        let issue = savePunchLedger(ledger)
        if issue == nil {
            currentDate = now
            if active.tracksOvertimeCost == true { moyuRunning = false }
        }
        return issue
    }

    func discardOpenPunchShift() -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard let active = punchLedger.active else { return .noOpenShift }
        var ledger = punchLedger
        ledger.shifts.removeLast()
        if ledger.shifts.isEmpty && ledger.annualLeaves == nil { ledger.timeZoneIdentifier = nil }
        let issue = savePunchLedger(ledger)
        if issue == nil && active.tracksOvertimeCost == true { moyuRunning = false }
        return issue
    }

    func clearTodayPunches(for day: Date, now: Date = Date()) -> PunchIssue? {
        guard !punchLedgerUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        var ledger = punchLedger
        guard ledger.calendar.startOfDay(for: now) == day else { return .dayChanged }
        guard ledger.clearDay(day) else { return .noPunchesToday }
        let clearedMoyu = punchMoyuShift?.day == day
        let issue = savePunchLedger(ledger)
        if issue == nil && clearedMoyu { moyuRunning = false }
        return issue
    }

    private func savePunchLedger(_ ledger: PunchLedger) -> PunchIssue? {
        guard let data = try? JSONEncoder().encode(ledger) else { return .unavailable }
        defaults.set(data, forKey: Self.punchLedgerKey)
        punchLedger = ledger
        return nil
    }

    private func settlePunchIfDue(at date: Date) -> PunchIssue? {
        var ledger = punchLedger
        guard ledger.settleAtMidnight(ifDueAt: date) else { return nil }
        let issue = savePunchLedger(ledger)
        if issue == nil { moyuRunning = false }
        return issue
    }

    // MARK: - 今日进度

    var status: WorkStatus { status(at: now) }

    private func status(at date: Date) -> WorkStatus {
        guard isConfigured else { return .restDay }
        let calendar = punchLedger.calendar
        if punchLedger.annualLeave(on: calendar.startOfDay(for: date)) != nil { return .annualLeave }
        if !isWorkday(date) { return .restDay }
        let minute = Self.minuteOfDay(date)
        if minute < startMinutes { return .beforeWork }
        if minute >= endMinutes { return .offWork }
        return .working
    }

    private var displayStatus: WorkStatus {
        if status == .annualLeave { return .annualLeave }
        if punchLedger.displayedClosedShift(at: now) != nil { return .offWork }
        let scheduled = status
        return scheduled == .offWork ? .working : scheduled
    }

    var displayState: WorkDisplayState {
        let phase = displayStatus
        return phase == .working && secondsToLunchEnd != nil ? .lunch : .status(phase)
    }

    var workedSecondsToday: Double {
        guard status == .working || status == .offWork else { return 0 }
        return workedSeconds(at: now)
    }

    private var todayAnnualLeave: PaidAnnualLeave? {
        punchLedger.annualLeave(on: punchLedger.calendar.startOfDay(for: now))
    }

    var todayEarned: Double { todayAnnualLeave?.gross ?? workedSecondsToday * perSecond }

    func todayIncome(in basis: IncomeBasis, payroll: PayrollSettings) -> Double {
        if basis == .takeHome, let takeHome = todayAnnualLeave?.takeHome { return takeHome }
        return todayEarned * incomeMultiplier(for: basis, payroll: payroll)
    }

    var todayHousingFundAccrued: Double? {
        guard effectiveIncomeBasis == .takeHome, !privacyMode, isConfigured, isScheduleValid,
              workdaysThisMonth > 0,
              let housing = payrollEstimate(for: settings)?.payments.first(where: { $0.id == .housing }) else { return nil }
        let monthlyContribution = housing.employee + (housing.employer ?? 0)
        return monthlyContribution / Double(workdaysThisMonth) * todayProgress
    }

    var todayProgress: Double {
        if status == .annualLeave { return 1 }
        guard status == .working || status == .offWork else { return 0 }
        return min(max(workedSecondsToday / dailyWorkSeconds, 0), 1)
    }

    var secondsToOffWork: Double {
        guard status == .working else { return 0 }
        let end = Double(endMinutes * 60)
        return max(0, end - AppStore.secondsOfDay(now))
    }

    var secondsToLunchEnd: Double? {
        guard status == .working else { return nil }
        return scheduledLunchRemaining(at: now)
    }

    private func scheduledLunchRemaining(at date: Date) -> Double? {
        guard lunchEnabled else { return nil }
        let seconds = Self.secondsOfDay(date)
        let end = Double(min(lunchEnd, endMinutes) * 60)
        guard seconds >= Double(lunchStart * 60), seconds < end else { return nil }
        return end - seconds
    }

    var displayedPayCycleEarned: Double {
        payCycleEarned(from: payday, in: effectiveIncomeBasis, payroll: settings.payroll)
    }

    func payCycleEarned(from payday: Int, in basis: IncomeBasis, payroll: PayrollSettings) -> Double {
        guard isConfigured else { return 0 }
        let calendar = punchLedger.calendar
        let today = calendar.startOfDay(for: now)
        var date = payCycle(containing: now, payday: payday, calendar: calendar).start
        var monthEnd = date
        var rate: Double = 0
        var total: Double = 0
        while date <= today {
            if date >= monthEnd {
                guard let month = calendar.dateInterval(of: .month, for: date) else { break }
                monthEnd = month.end
                let days = workdays(inMonthOf: date, settings: settings, calendar: calendar)
                let multiplier = incomeMultiplier(for: basis, payroll: payroll, at: date)
                rate = days > 0 ? monthlySalary * multiplier / Double(days) : 0
            }
            if let leave = punchLedger.annualLeave(on: date) {
                total += basis == .takeHome ? leave.takeHome ?? leave.gross * incomeMultiplier(for: basis, payroll: payroll, at: date) : leave.gross
            } else if isWorkday(date, calendar: calendar) {
                total += rate * (date == today ? todayProgress : 1)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = calendar.startOfDay(for: next)
        }
        return total
    }

    func payCycle(containing date: Date) -> DateInterval {
        payCycle(containing: date, payday: payday, calendar: punchLedger.calendar)
    }

    func resolvedPayday(inMonthOf date: Date) -> Date {
        paydayDate(payday, inMonthOf: date, calendar: punchLedger.calendar)
    }

    private func payCycle(containing date: Date, payday: Int, calendar: Calendar) -> DateInterval {
        let month = calendar.dateInterval(of: .month, for: date)!
        let paydayThisMonth = paydayDate(payday, inMonthOf: month.start, calendar: calendar)
        if date < paydayThisMonth {
            let previousPayday = paydayDate(payday, inMonthOf: month.start.addingTimeInterval(-1), calendar: calendar)
            return DateInterval(start: previousPayday, end: paydayThisMonth)
        }
        return DateInterval(start: paydayThisMonth, end: paydayDate(payday, inMonthOf: month.end, calendar: calendar))
    }

    private func paydayDate(_ day: Int, inMonthOf date: Date, calendar: Calendar) -> Date {
        let month = calendar.dateInterval(of: .month, for: date)!
        if day != AppSettings.linZijinPayday {
            return calendar.date(byAdding: .day, value: min(max(day, 1), 28) - 1, to: month.start)!
        }

        var workdays = 0
        var lastWorkday: Date?
        var current = month.start
        while current < month.end {
            if isWorkday(current, calendar: calendar) {
                workdays += 1
                lastWorkday = current
                if workdays == 5 { return current }
            }
            current = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: current)!)
        }
        return lastWorkday ?? calendar.startOfDay(for: month.end.addingTimeInterval(-1))
    }

    /// "明天 09:00" / "周一 09:00"
    var nextWorkdayText: String {
        let c = punchLedger.calendar
        let today = c.startOfDay(for: now)
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        for offset in 1...370 {
            guard let date = c.date(byAdding: .day, value: offset, to: today) else { continue }
            let weekday = c.component(.weekday, from: date)
            guard isWorkday(date) else { continue }
            guard punchLedger.annualLeave(on: date) == nil else { continue }
            let prefix: String
            if offset == 1 {
                prefix = "明天"
            } else if offset <= 7 {
                prefix = names[weekday - 1]
            } else {
                let parts = c.dateComponents([.month, .day], from: date)
                prefix = "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日"
            }
            return prefix + " " + Fmt.clock(startMinutes)
        }
        return Fmt.clock(startMinutes)
    }

    var paydayText: String {
        let d = daysToPayday
        return d == 0 ? "今天" : "\(d) 天"
    }

    var daysToPayday: Int {
        let c = punchLedger.calendar
        let todayStart = c.startOfDay(for: now)
        let cycle = payCycle(containing: now)
        let target = c.isDate(cycle.start, inSameDayAs: todayStart) ? cycle.start : cycle.end
        return max(c.dateComponents([.day], from: todayStart, to: target).day ?? 0, 0)
    }

    var moyuEarned: Double { moyuSeconds * perSecond }

    func manualMoyuMinuteLimit(at date: Date) -> Int {
        guard !privacyMode, !punchLedgerUnavailable else { return 0 }
        let day = punchLedger.calendar.startOfDay(for: date)
        let punches = moyuPunchIndices(on: day)
        if !punches.isEmpty {
            let available = punches.reduce(0.0) { $0 + punchLedger.shifts[$1].availableMoyuSeconds(through: date) }
            return Int(available / 60)
        }
        guard punchLedger.active == nil, !punchLedger.hasPunches(on: day),
              status(at: date) == .working || status(at: date) == .offWork else { return 0 }
        return Int(max(0, workedSeconds(at: date) - scheduledMoyuSeconds(on: Self.dayKey(date))) / 60)
    }

    func addManualMoyu(minutes: Int, for day: Date, at date: Date = Date()) -> PunchIssue? {
        guard !privacyMode else { return .privacyLocked }
        guard !punchLedgerUnavailable else { return .unavailable }
        guard minutes > 0 else { return .invalidMoyuMinutes }
        guard day == punchLedger.calendar.startOfDay(for: date) else { return .dayChanged }
        if let issue = settlePunchIfDue(at: date) { return issue }
        guard minutes <= manualMoyuMinuteLimit(at: date) else { return .moyuExceedsWorkedTime }

        var remaining = Double(minutes) * 60
        let punches = moyuPunchIndices(on: day)
        if punches.isEmpty {
            let key = Self.dayKey(date)
            let total = scheduledMoyuSeconds(on: key) + remaining
            if key == lastDayKey {
                moyuSeconds = total
            } else {
                defaults.set(total, forKey: "moyu." + key)
            }
            return nil
        }

        var ledger = punchLedger
        for index in punches where remaining > 0 {
            let added = min(remaining, ledger.shifts[index].availableMoyuSeconds(through: date))
            if added > 0 {
                ledger.shifts[index].manualMoyuSeconds = (ledger.shifts[index].manualMoyuSeconds ?? 0) + added
                remaining -= added
            }
        }
        currentDate = date
        return savePunchLedger(ledger)
    }

    private func moyuPunchIndices(on day: Date) -> [Int] {
        punchLedger.shifts.indices.reversed().prefix { punchLedger.shifts[$0].day >= day }.filter {
            punchLedger.shifts[$0].day == day && punchLedger.shifts[$0].tracksOvertimeCost == true
        }
    }

    private func scheduledMoyuSeconds(on day: String) -> Double {
        day == lastDayKey ? moyuSeconds : defaults.double(forKey: "moyu." + day)
    }

    var punchMoyuShift: PunchShift? {
        guard let active = punchLedger.active, active.tracksOvertimeCost == true else { return nil }
        return active
    }

    var canToggleMoyu: Bool { canToggleMoyu(at: now) }

    private func canToggleMoyu(at date: Date) -> Bool {
        !isMoyuLunch(at: date) && (moyuRunning || canStartMoyu(at: date))
    }

    private func isMoyuLunch(at date: Date) -> Bool {
        if let shift = punchMoyuShift {
            guard let lunch = shift.lunch else { return false }
            return lunch.start <= date && date < lunch.end
        }
        return status(at: date) == .working && scheduledLunchRemaining(at: date) != nil
    }

    private func canStartMoyu(at date: Date) -> Bool {
        if let shift = punchMoyuShift { return date >= shift.start && !shift.needsCorrection(at: date) }
        let today = punchLedger.calendar.startOfDay(for: date)
        return status(at: date) == .working && punchLedger.displayedClosedShift(at: date)?.day != today
    }

    func toggleMoyu(at date: Date = Date()) {
        guard canToggleMoyu(at: date) else { return }
        setMoyuRunning(!moyuRunning, at: date)
    }

    private func setMoyuRunning(_ running: Bool, at date: Date) {
        if punchLedger.active != nil {
            guard settlePunchIfDue(at: date) == nil, punchLedger.active != nil else { return }
        }
        if punchMoyuShift != nil {
            var ledger = punchLedger
            let last = ledger.shifts.count - 1
            if running {
                ledger.shifts[last].startMoyu(at: date)
            } else {
                ledger.shifts[last].stopMoyu(at: date)
            }
            guard savePunchLedger(ledger) == nil else { return }
        }
        moyuRunning = running
    }

    // MARK: - 无效会议计价

    var meetingRunning: Bool { meetingTimer.startedAt != nil }
    var todayMeetingSeconds: TimeInterval { meetingSeconds(on: now, through: now) }
    var todayMeetingCost: Double { displayedIncome(todayMeetingSeconds * perSecond) }
    var canToggleMeeting: Bool { !privacyMode && (meetingRunning || (isConfigured && isScheduleValid)) }

    func meetingSeconds(on day: Date, through date: Date) -> TimeInterval {
        meetingTimer.seconds(on: day, through: date, calendar: punchLedger.calendar)
    }

    func toggleMeeting(at date: Date = Date()) {
        guard canToggleMeeting else { return }
        var next = meetingTimer
        if meetingRunning {
            next.stop(at: date, calendar: punchLedger.calendar)
        } else {
            next.startedAt = date
        }
        guard let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: Self.meetingTimerKey)
        currentDate = date
        meetingTimer = next
    }

    // MARK: - 自费上班支出

    var canRecordWorkExpense: Bool { !privacyMode && !workExpensesUnavailable }

    var currentPayCycleExpenses: [WorkExpense] {
        workExpenses.entries(in: payCycle(containing: now))
    }

    var currentPayCycleExpenseTotal: Double {
        workExpenses.total(in: payCycle(containing: now))
    }

    func workExpenses(on day: Date) -> [WorkExpense] {
        workExpenses.entries(on: day, calendar: punchLedger.calendar)
    }

    func workExpenseTotal(on day: Date) -> Double {
        workExpenses.total(on: day, calendar: punchLedger.calendar)
    }

    func workExpenses(in period: DateInterval) -> [WorkExpense] {
        workExpenses.entries(in: period)
    }

    func workExpenseTotal(in period: DateInterval) -> Double {
        workExpenses.total(in: period)
    }

    @discardableResult
    func addWorkExpense(amount: Double, category: WorkExpenseCategory, note: String,
                        on day: Date, now: Date = Date()) -> WorkExpenseIssue? {
        let calendar = punchLedger.calendar
        let targetDay = calendar.startOfDay(for: day)
        let entryDate: Date
        if calendar.isDate(now, inSameDayAs: targetDay) {
            entryDate = now
        } else {
            let nowDay = calendar.startOfDay(for: now)
            let elapsed = max(0, now.timeIntervalSince(nowDay))
            let nextDay = calendar.date(byAdding: .day, value: 1, to: targetDay)
                ?? targetDay.addingTimeInterval(24 * 3600)
            let maxOffset = max(0, nextDay.timeIntervalSince(targetDay) - 1)
            entryDate = targetDay.addingTimeInterval(min(elapsed, maxOffset))
        }
        return addWorkExpense(amount: amount, category: category, note: note, at: entryDate)
    }

    @discardableResult
    func addWorkExpense(amount: Double, category: WorkExpenseCategory, note: String,
                        at date: Date = Date()) -> WorkExpenseIssue? {
        guard !workExpensesUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        let normalizedAmount = WorkExpenseLedger.rounded(amount)
        guard amount.isFinite, normalizedAmount >= 0.01, Payroll.validAmount(normalizedAmount) else {
            return .invalidAmount
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedNote.count <= WorkExpense.noteLimit else { return .noteTooLong }

        let calendar = punchLedger.calendar
        let entry = WorkExpense(id: UUID(), date: date, day: calendar.startOfDay(for: date),
                                amount: normalizedAmount, category: category, note: trimmedNote)
        var next = workExpenses
        next.entries.append(entry)
        return saveWorkExpenses(next)
    }

    @discardableResult
    func updateWorkExpense(id: UUID, amount: Double, category: WorkExpenseCategory,
                           note: String) -> WorkExpenseIssue? {
        guard !workExpensesUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        let normalizedAmount = WorkExpenseLedger.rounded(amount)
        guard amount.isFinite, normalizedAmount >= 0.01, Payroll.validAmount(normalizedAmount) else {
            return .invalidAmount
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedNote.count <= WorkExpense.noteLimit else { return .noteTooLong }

        var next = workExpenses
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else { return .notFound }
        let existing = next.entries[index]
        if existing.amount == normalizedAmount && existing.category == category && existing.note == trimmedNote {
            return nil
        }
        next.entries[index] = WorkExpense(id: existing.id, date: existing.date, day: existing.day,
                                          amount: normalizedAmount, category: category, note: trimmedNote)
        return saveWorkExpenses(next)
    }

    @discardableResult
    func deleteWorkExpense(id: UUID) -> WorkExpenseIssue? {
        guard !workExpensesUnavailable else { return .unavailable }
        guard !privacyMode else { return .privacyLocked }
        var next = workExpenses
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else { return .notFound }
        next.entries.remove(at: index)
        return saveWorkExpenses(next)
    }

    private func saveWorkExpenses(_ ledger: WorkExpenseLedger) -> WorkExpenseIssue? {
        guard let data = try? JSONEncoder().encode(ledger) else { return .unavailable }
        defaults.set(data, forKey: Self.workExpensesKey)
        workExpenses = ledger
        return nil
    }

    // MARK: - 顶栏标题

    var effectiveIncomeBasis: IncomeBasis { settings.payroll.enabled ? incomeBasis : .gross }

    /// 为缺少到手时薪的打卡提供显示用估算，保留账本内的原始数据和已有时薪。
    func punchShiftsWithEstimatedTakeHome(_ shifts: [PunchShift]) -> (shifts: [PunchShift], estimatedStarts: Set<Date>) {
        let payroll = settings.payroll
        let salary = monthlySalary
        guard payroll.enabled, payroll.isValid, salary > 0, Payroll.validAmount(salary) else {
            return (shifts, [])
        }

        let calendar = punchLedger.calendar
        var monthlyRatios: [Date: Double] = [:]
        var estimatedStarts = Set<Date>()
        let projected = shifts.map { shift in
            guard shift.takeHomePerSecond == nil,
                  let month = calendar.dateInterval(of: .month, for: shift.day)?.start else { return shift }
            let ratio: Double
            if let existing = monthlyRatios[month] {
                ratio = existing
            } else {
                let parts = calendar.dateComponents([.year, .month], from: month)
                guard let year = parts.year, let monthNumber = parts.month else { return shift }
                ratio = Payroll.estimate(gross: salary, settings: payroll, year: year, month: monthNumber).takeHome / salary
                monthlyRatios[month] = ratio
            }
            var estimate = shift
            estimate.takeHomePerSecond = shift.grossPerSecond * ratio
            estimatedStarts.insert(shift.start)
            return estimate
        }
        return (projected, estimatedStarts)
    }

    func selectIncomeBasis(_ basis: IncomeBasis) {
        guard basis == .gross || settings.payroll.enabled else { return }
        if incomeBasis != basis { incomeBasis = basis }
    }

    var payrollPeriod: (year: Int, month: Int) { Self.payrollPeriod(at: now) }

    private static func payrollPeriod(at date: Date) -> (year: Int, month: Int) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return (components.year ?? 2000, components.month ?? 1)
    }

    func payrollEstimate(for candidate: AppSettings, at date: Date? = nil) -> PayrollResult? {
        guard candidate.payroll.enabled, candidate.payroll.isValid,
              Payroll.validAmount(candidate.monthlySalary) else { return nil }
        let period = Self.payrollPeriod(at: date ?? now)
        return Payroll.estimate(gross: candidate.monthlySalary, settings: candidate.payroll,
                                year: period.year, month: period.month)
    }

    func displayedIncome(_ gross: Double) -> Double {
        gross * incomeMultiplier(for: effectiveIncomeBasis, payroll: settings.payroll)
    }

    func incomeMultiplier(for basis: IncomeBasis, payroll: PayrollSettings, at date: Date? = nil) -> Double {
        guard basis == .takeHome, monthlySalary > 0 else { return 1 }
        var configuration = settings
        configuration.payroll = payroll
        guard let estimate = payrollEstimate(for: configuration, at: date) else { return 1 }
        return estimate.takeHome / monthlySalary
    }

    /// 辅助功能和设置预览使用同样的隐私遮挡。
    static func privacySafeTitle(_ title: String, isPrivate: Bool) -> String {
        guard isPrivate else { return title }
        var start = title.firstIndex(of: "¥") ?? title.firstIndex(where: Fmt.isMenuBarDigit) ?? title.endIndex
        if start != title.startIndex, start != title.endIndex, title[start] == "¥" {
            let preceding = title.index(before: start)
            if title[preceding] == "−" || title[preceding] == "+" { start = preceding }
        }
        let prefix = title[..<start]
        let visiblePrefix = AppSettings.leadingEmoji(in: title) == nil ? String(prefix) : "•" + prefix.dropFirst()
        return visiblePrefix + String(repeating: "•", count: title[start...].count)
    }

    var contextMenuSummary: String {
        guard isConfigured else { return "还没设置月薪" }
        let label = "今日" + effectiveIncomeBasis.title
        return privacyMode ? label + " ••••" : label + " ¥" + Fmt.money(todayIncome(in: effectiveIncomeBasis, payroll: settings.payroll))
    }

    var menuBarTitle: String {
        menuBarTitle(for: settings, incomeBasis: effectiveIncomeBasis, moyuRunning: moyuRunning)
    }

    func menuBarTitle(for appearance: AppSettings, incomeBasis: IncomeBasis, payroll: PayrollSettings? = nil,
                      moyuRunning: Bool = false) -> String {
        let phase = displayStatus
        let payroll = payroll ?? settings.payroll
        let ledgerAmounts = appearance.menuBarMode == .punchLedger
            ? punchLedger.totals(for: punchLedger.displayDay(at: now), through: now)
                .display(in: incomeBasis).amounts : nil
        return formatMenuBarTitle(for: appearance, status: phase,
                                  lunchRemaining: phase == .working ? secondsToLunchEnd : nil,
                                  offWorkRemaining: secondsToOffWork,
                                  referenceAdjustment: ledgerAmounts?.displayAdjustment ?? 0,
                                  moyuRunning: moyuRunning) {
            switch appearance.menuBarMode {
            case .today: return todayIncome(in: incomeBasis, payroll: payroll)
            case .month: return payCycleEarned(from: appearance.payday, in: incomeBasis, payroll: payroll)
            case .hourly: return hourlyRate * incomeMultiplier(for: incomeBasis, payroll: payroll)
            case .punchLedger: return ledgerAmounts?.earned ?? 0
            case .countdown, .iconOnly: return 0
            }
        }
    }

    // 账本按当前金额和差额定宽，其他模式预留切换状态所需的空间。
    var menuBarSizingTitles: [String] {
        guard isConfigured else { return [settings.menuBarEmoji] }
        let appearance = settings
        let incomeLimit: Double
        switch appearance.menuBarMode {
        case .today: incomeLimit = dayRate
        case .month: incomeLimit = monthlySalary
        case .hourly: incomeLimit = hourlyRate
        case .punchLedger: return []
        case .countdown, .iconOnly: incomeLimit = 0
        }
        let workDuration = Double(max(0, endMinutes - startMinutes) * 60)
        let lunchDuration = Double(max(0, min(lunchEnd, endMinutes) - lunchStart) * 60)
        func sample(_ status: WorkStatus, lunch: Double? = nil, remaining: Double = 0) -> String {
            formatMenuBarTitle(for: appearance, status: status, lunchRemaining: lunch, offWorkRemaining: remaining) {
                incomeLimit
            }
        }

        var titles = [sample(.working, remaining: workDuration), sample(.offWork),
                      sample(.beforeWork), sample(.restDay), sample(.annualLeave)]
        if appearance.menuBarMode == .countdown {
            titles.append(sample(.working))
            titles.append(sample(.working, remaining: min(workDuration, 59 * 60)))
        }
        if lunchEnabled, lunchDuration > 0 {
            titles.append(sample(.working, lunch: lunchDuration))
            if appearance.menuBarMode == .countdown {
                // 整点、分钟及不足一分钟使用不同的文字宽度。
                titles += [sample(.working, lunch: min(lunchDuration, 59 * 60)), sample(.working, lunch: 59)]
                if lunchDuration > 3600 {
                    let hoursWithMinutes = floor((lunchDuration - 60) / 3600)
                    titles.append(sample(.working, lunch: hoursWithMinutes * 3600 + 60))
                }
            }
        }
        return titles
    }

    private func formatMenuBarTitle(for appearance: AppSettings, status workStatus: WorkStatus,
                                    lunchRemaining: Double?, offWorkRemaining: Double,
                                    referenceAdjustment: Double = 0, moyuRunning: Bool = false,
                                    income: () -> Double) -> String {
        let phaseEmoji: String
        let phaseLabel: String?
        if lunchRemaining != nil {
            phaseEmoji = appearance.menuBarLunchEmoji
            phaseLabel = "午休中"
        } else if workStatus == .offWork {
            phaseEmoji = appearance.menuBarOffWorkEmoji
            phaseLabel = workStatus.label
        } else {
            phaseEmoji = appearance.menuBarEmoji
            phaseLabel = nil
        }
        let emoji = moyuRunning ? "🐟" : phaseEmoji
        guard isConfigured, appearance.menuBarMode != .iconOnly else { return emoji }
        let prefix = appearance.showEmoji ? emoji + " " : ""
        if let lunchRemaining, appearance.menuBarMode == .countdown {
            return prefix + "午休中 · " + Fmt.remaining(lunchRemaining)
        }
        if let phaseLabel, appearance.menuBarMode != .punchLedger { return prefix + phaseLabel }

        switch appearance.menuBarMode {
        case .today:
            if workStatus == .restDay { return prefix + "休息日" }
            return prefix + "¥" + Fmt.money(income())
        case .month:
            return prefix + "¥" + Fmt.money(income(), decimals: 0)
        case .hourly:
            return prefix + "¥" + Fmt.money(income()) + "/时"
        case .punchLedger:
            let reference = Fmt.referenceAmount(referenceAdjustment).map { " " + $0 } ?? ""
            let status = workStatus == .offWork ? WorkStatus.offWork.label + " · " : ""
            return prefix + status + Fmt.currency(income()) + reference
        case .countdown:
            if workStatus == .annualLeave { return prefix + workStatus.label }
            if workStatus == .restDay { return prefix + "休息日" }
            if workStatus == .beforeWork { return prefix + "未开工" }
            if offWorkRemaining <= 0 { return prefix + "待打卡" }
            return prefix + Fmt.countdown(offWorkRemaining)
        case .iconOnly:
            return emoji
        }
    }

    // MARK: - 时间工具

    static func minuteOfDay(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func secondsOfDay(_ date: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return Double((c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0))
    }

    func workedSeconds(at date: Date) -> Double {
        let sec = AppStore.secondsOfDay(date)
        let start = Double(startMinutes * 60)
        let end = Double(endMinutes * 60)
        guard sec > start else { return 0 }
        let capped = min(sec, end)
        var worked = capped - start
        if lunchEnabled {
            let ls = Double(lunchStart * 60)
            let le = Double(lunchEnd * 60)
            let overlap = min(capped, le) - max(start, ls)
            if overlap > 0 { worked -= overlap }
        }
        return max(0, worked)
    }

    /// 兼容 [Int] / ["2","3"] / NSNumber 三种写法
    static func readWeekdays(_ raw: Any?) -> Set<Int> {
        guard let array = raw as? [Any] else { return [2, 3, 4, 5, 6] }
        var result = Set<Int>()
        for item in array {
            if let value = item as? Int {
                result.insert(value)
            } else if let value = item as? String, let parsed = Int(value) {
                result.insert(parsed)
            } else if let value = item as? NSNumber {
                result.insert(value.intValue)
            }
        }
        let valid = result.filter { (1...7).contains($0) }
        return valid.isEmpty ? [2, 3, 4, 5, 6] : Set(valid)
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: - 重置

    func resetAll() {
        if moyuRunning && punchMoyuShift != nil { setMoyuRunning(false, at: Date()) }
        monthlySalary = 0
        moyuSeconds = 0
        moyuRunning = false
    }

    func restoreFactoryDefaults(in domain: String) {
        workdaySyncToken = UUID()
        workdaySyncTask?.cancel()
        workdaySyncTask = nil
        isWorkdaySyncing = false
        workdaySyncError = nil
        workdayYears = []
        workdayOverrides = [:]

        moyuRunning = false
        moyuSeconds = 0
        meetingTimer = MeetingTimer()
        workExpensesUnavailable = false
        workExpenses = WorkExpenseLedger()
        currentDate = Date()
        lastDayKey = Self.dayKey(currentDate)
        settings = AppSettings()
        incomeBasis = .gross
        privacyPassword = nil
        privacyMode = false
        punchLedgerUnavailable = false
        punchLedger = PunchLedger()

        // 状态属性会写入默认值，最后移除应用自己的域，让首次引导和历史记录一起清空。
        defaults.removePersistentDomain(forName: domain)
    }
}
