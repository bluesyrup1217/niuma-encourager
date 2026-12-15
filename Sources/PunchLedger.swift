import Foundation

struct PunchShift: Codable, Identifiable {
    enum Settlement: String, Codable {
        case manual, midnight
    }

    struct MoyuSession: Codable {
        let start: Date
        var end: Date?
    }

    var start: Date
    var end: Date?
    let day: Date
    let period: DateInterval
    var scheduled: DateInterval?
    var lunch: DateInterval?
    var grossPerSecond: Double
    var takeHomePerSecond: Double?
    // 缺省表示沿用升级前的班内收入和班外扣费算法。
    var normalSeconds: Double?
    // 旧账单沿用记录创建时的计费规则。
    var accruesByHour: Bool?
    var tracksOvertimeCost: Bool?
    var moyuSessions: [MoyuSession]?
    var manualMoyuSeconds: Double?
    var settlement: Settlement?
    var overtimeContinuation: Bool?
    var isBackfilled: Bool?

    var id: Date { start }
    static let maximumDuration: TimeInterval = 24 * 60 * 60
    var latestEnd: Date { start.addingTimeInterval(Self.maximumDuration) }

    func needsCorrection(at date: Date) -> Bool { end == nil && date > latestEnd }

    var isMoyuRunning: Bool { moyuSessions?.last.map { $0.end == nil } == true }

    mutating func startMoyu(at date: Date) {
        guard !isMoyuRunning else { return }
        let start = max(date, moyuSessions?.last?.end ?? date)
        moyuSessions = (moyuSessions ?? []) + [MoyuSession(start: start)]
    }

    mutating func stopMoyu(at date: Date) {
        guard let last = moyuSessions?.last, last.end == nil, let count = moyuSessions?.count else { return }
        moyuSessions?[count - 1].end = max(last.start, date)
    }

    mutating func settle(at date: Date, method: Settlement) {
        end = date
        settlement = method
        stopMoyu(at: date)
    }

    func moyuSeconds(through date: Date) -> Double {
        let stop = end ?? date
        guard !needsCorrection(at: stop), stop > start else { return 0 }
        let timed = (moyuSessions ?? []).reduce(0.0) { total, session in
            let from = max(start, session.start)
            let to = min(stop, session.end ?? stop)
            guard to > from else { return total }
            return total + timeExcludingLunch(from: from, to: to)
        }
        guard let manualMoyuSeconds else { return timed }
        return timed + min(manualMoyuSeconds, max(0, timeExcludingLunch(from: start, to: stop) - timed))
    }

    func availableMoyuSeconds(through date: Date) -> Double {
        let stop = end ?? date
        guard !needsCorrection(at: stop), stop > start else { return 0 }
        return max(0, timeExcludingLunch(from: start, to: stop) - moyuSeconds(through: date))
    }

    private func timeExcludingLunch(from start: Date, to end: Date) -> Double {
        let lunchSeconds = lunch.map { max(0, min(end, $0.end).timeIntervalSince(max(start, $0.start))) } ?? 0
        return end.timeIntervalSince(start) - lunchSeconds
    }

    fileprivate func recordedTotals(through date: Date) -> PunchTotals {
        let stop = end ?? date
        guard !needsCorrection(at: stop), stop > start else { return PunchTotals() }
        func overlap(_ interval: DateInterval?) -> Double {
            guard let interval else { return 0 }
            return max(0, min(stop, interval.end).timeIntervalSince(max(start, interval.start)))
        }

        let scheduledSeconds = overlap(scheduled)
        let regular = max(0, scheduledSeconds - overlap(lunch))
        let extra = max(0, stop.timeIntervalSince(start) - scheduledSeconds)
        return PunchTotals(regularSeconds: regular, extraSeconds: extra, normalSeconds: nil,
                           gross: .init(base: regular * grossPerSecond, deduction: extra * grossPerSecond),
                           takeHome: takeHomePerSecond.map { .init(base: regular * $0, deduction: extra * $0) })
    }
}

struct PaidAnnualLeave: Codable {
    let day: Date
    let gross: Double
    let takeHome: Double?
}

struct PunchTotals {
    struct Amounts {
        var base = 0.0
        var credit = 0.0
        var deduction = 0.0
        var overtimeCost = 0.0
        var moyuCredit = 0.0
        var settlementCredit = 0.0
        var paidLeave = 0.0
        var earned: Double { base + credit - deduction + paidLeave }
        var settledIncome: Double { earned + settlementCredit }
        var referenceAdjustment: Double { moyuCredit - overtimeCost }
        var displayAdjustment: Double { settlementCredit + referenceAdjustment }

        mutating func add(_ other: Self) {
            base += other.base
            credit += other.credit
            deduction += other.deduction
            overtimeCost += other.overtimeCost
            moyuCredit += other.moyuCredit
            settlementCredit += other.settlementCredit
            paidLeave += other.paidLeave
        }
    }

    struct Display {
        let basis: IncomeBasis
        let amounts: Amounts
        let effectiveHourly: Double?

        var basisTitle: String { basis == .takeHome ? "估算到手" : basis.title }
    }

    var regularSeconds = 0.0
    var extraSeconds = 0.0
    var normalSeconds: Double? = 0
    var moyuSeconds = 0.0
    var gross = Amounts()
    var takeHome: Amounts? = Amounts()
    var paidLeaveDays = 0

    var workedSeconds: Double { regularSeconds + extraSeconds }
    var hasPaidActivity: Bool { workedSeconds > 0 || paidLeaveDays > 0 }

    func display(in requestedBasis: IncomeBasis) -> Display {
        let estimate = requestedBasis == .takeHome && hasPaidActivity ? takeHome : nil
        let amounts = estimate ?? gross
        let hourly = workedSeconds > 0 ? (amounts.earned - amounts.paidLeave + amounts.displayAdjustment) / workedSeconds * 3600 : nil
        return Display(basis: estimate == nil ? .gross : .takeHome, amounts: amounts, effectiveHourly: hourly)
    }

    mutating func add(_ other: Self) {
        guard other.hasPaidActivity else { return }
        regularSeconds += other.regularSeconds
        extraSeconds += other.extraSeconds
        moyuSeconds += other.moyuSeconds
        paidLeaveDays += other.paidLeaveDays
        normalSeconds = normalSeconds.flatMap { sum in other.normalSeconds.map { sum + $0 } }
        gross.add(other.gross)
        if let estimate = other.takeHome {
            takeHome?.add(estimate)
        } else {
            takeHome = nil
        }
    }
}

enum PunchHourlyBand: CaseIterable {
    case below75, from75, from90

    init?(display: PunchTotals.Display, shifts: [PunchShift]) {
        // 续班影响等效时薪，但比较基准沿用当天首笔正常打卡的时薪。
        guard let shift = shifts.first(where: { $0.overtimeContinuation != true }),
              let hourly = display.effectiveHourly, hourly.isFinite else { return nil }
        let rate = display.basis == .takeHome ? shift.takeHomePerSecond : shift.grossPerSecond
        guard let rate, rate.isFinite, rate > 0 else { return nil }
        let ratio = hourly / (rate * 3600)
        guard ratio.isFinite else { return nil }
        // 避免计费中的浮点运算把正好达到阈值的记录归到下一档。
        if ratio >= 0.90 - 1e-12 { self = .from90 }
        else if ratio >= 0.75 - 1e-12 { self = .from75 }
        else { self = .below75 }
    }
}

struct PunchLedger: Codable {
    var timeZoneIdentifier: String?
    var shifts: [PunchShift] = []
    // 缺省兼容没有年假字段的旧账本。
    var annualLeaves: [PaidAnnualLeave]?

    func annualLeave(on day: Date) -> PaidAnnualLeave? { annualLeaves?.first { $0.day == day } }

    func overlapsAnnualLeave(start: Date, end: Date) -> Bool {
        annualLeaves?.contains { leave in
            guard let nextDay = calendar.dateInterval(of: .day, for: leave.day)?.end else { return false }
            return start < nextDay && end > leave.day
        } ?? false
    }

    var active: PunchShift? { shifts.last.flatMap { $0.end == nil ? $0 : nil } }

    func displayDay(at date: Date) -> Date {
        if let active { return active.day }
        let today = calendar.startOfDay(for: date)
        if annualLeave(on: today) != nil { return today }
        if let closed = displayedClosedShift(at: date) { return closed.day }
        return today
    }

    func displayedClosedShift(at date: Date) -> PunchShift? {
        guard let last = shifts.last, last.settlement != .midnight, let end = last.end,
              end <= date, calendar.isDate(end, inSameDayAs: date) else { return nil }
        return last
    }

    mutating func settleAtMidnight(ifDueAt date: Date) -> Bool {
        guard let active, let midnight = calendar.dateInterval(of: .day, for: active.day)?.end,
              midnight > active.start, date >= midnight else { return false }
        shifts[shifts.count - 1].settle(at: midnight, method: .midnight)
        return true
    }

    func hasPunches(on day: Date) -> Bool {
        shifts.reversed().prefix { $0.day >= day }.contains { $0.day == day }
    }

    func isDayClosed(_ day: Date) -> Bool {
        shifts.reversed().prefix { $0.day >= day }.contains { $0.day == day && $0.end != nil }
    }

    mutating func clearDay(_ day: Date) -> Bool {
        guard hasPunches(on: day) else { return false }
        shifts.removeAll { $0.day == day }
        return true
    }

    /// 本期旧记录按当天第一笔打卡保存的作息和时薪补齐日薪基准。
    mutating func upgradeUnsettledDays(at date: Date) -> Bool {
        var changed = false
        if let active, active.accruesByHour == true, active.tracksOvertimeCost != true {
            shifts[shifts.count - 1].tracksOvertimeCost = true
            changed = true
        }
        guard shifts.contains(where: { $0.normalSeconds == nil }) else { return changed }
        let current = (shifts.last?.period).flatMap { date >= $0.start && date < $0.end ? $0 : nil }
        let openDay = active?.day
        let eligible = shifts.indices.filter {
            shifts[$0].overtimeContinuation != true && (shifts[$0].period == current || shifts[$0].day == openDay)
        }
        let days = Dictionary(grouping: eligible, by: { shifts[$0].day })
        for indices in days.values {
            let first = shifts[indices[0]]
            guard first.period == current || (indices.count == 1 && first.end == nil),
                  indices.contains(where: { shifts[$0].normalSeconds == nil }) else { continue }
            let normal = first.normalSeconds
                ?? max(0, (first.scheduled?.duration ?? 0) - (first.lunch?.duration ?? 0))
            for index in indices {
                let shift = shifts[index]
                shifts[index] = PunchShift(start: shift.start, end: shift.end, day: shift.day, period: shift.period,
                                           scheduled: first.scheduled, lunch: first.lunch,
                                           grossPerSecond: first.grossPerSecond, takeHomePerSecond: first.takeHomePerSecond,
                                           normalSeconds: normal, accruesByHour: shift.accruesByHour,
                                           tracksOvertimeCost: shift.tracksOvertimeCost, moyuSessions: shift.moyuSessions,
                                           manualMoyuSeconds: shift.manualMoyuSeconds,
                                           settlement: shift.settlement, overtimeContinuation: shift.overtimeContinuation,
                                           isBackfilled: shift.isBackfilled)
            }
            changed = true
        }
        return changed
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
        return calendar
    }

    func totals(for day: Date, through date: Date) -> PunchTotals {
        Self.totals(shifts.reversed().prefix { $0.day >= day }.filter { $0.day == day },
                    annualLeaves: (annualLeaves ?? []).filter { $0.day == day }, through: date)
    }

    func confirmedTotals(for period: DateInterval, through date: Date = Date()) -> PunchTotals {
        Self.totals(shifts.reversed().prefix { $0.day >= period.start }.filter { $0.day < period.end && $0.end != nil },
                    annualLeaves: (annualLeaves ?? []).filter { $0.day >= period.start && $0.day < period.end },
                    through: date)
    }

    static func totals(_ shifts: some Sequence<PunchShift>, annualLeaves: [PaidAnnualLeave] = [], through date: Date) -> PunchTotals {
        var totals = Dictionary(grouping: shifts, by: \.day).values.reduce(into: PunchTotals()) {
            $0.add(dailyTotals($1, through: date))
        }
        for leave in annualLeaves where leave.day <= date {
            totals.add(PunchTotals(gross: .init(paidLeave: leave.gross),
                                   takeHome: leave.takeHome.map { .init(paidLeave: $0) }, paidLeaveDays: 1))
        }
        return totals
    }

    private static func dailyTotals(_ shifts: [PunchShift], through date: Date) -> PunchTotals {
        var totals = regularDayTotals(shifts.filter { $0.overtimeContinuation != true }, through: date)
        for shift in shifts where shift.overtimeContinuation == true {
            let worked = shift.recordedTotals(through: date).workedSeconds
            let moyu = shift.moyuSeconds(through: date)
            func amounts(at rate: Double) -> PunchTotals.Amounts {
                .init(overtimeCost: worked * rate, moyuCredit: moyu * rate)
            }
            totals.add(PunchTotals(extraSeconds: worked, moyuSeconds: moyu,
                                  gross: amounts(at: shift.grossPerSecond), takeHome: shift.takeHomePerSecond.map(amounts(at:))))
        }
        return totals
    }

    private static func regularDayTotals(_ shifts: [PunchShift], through date: Date) -> PunchTotals {
        var totals = shifts.reduce(into: PunchTotals()) { $0.add($1.recordedTotals(through: date)) }
        guard let shift = shifts.first, let normal = shift.normalSeconds,
              totals.workedSeconds > 0 else { return totals }

        let worked = totals.workedSeconds
        let difference = normal - worked
        let hourly = shift.accruesByHour == true
        if hourly {
            totals.regularSeconds = min(worked, normal)
            totals.extraSeconds = max(0, -difference)
        }
        let moyuSeconds = shifts.reduce(0) { $0 + $1.moyuSeconds(through: date) }
        totals.moyuSeconds = moyuSeconds
        let settled = shifts.allSatisfy { $0.end != nil } && shifts.contains { $0.settlement != nil }
        func amounts(at rate: Double) -> PunchTotals.Amounts {
            let overtime = max(0, -difference) * rate
            if shift.tracksOvertimeCost == true {
                return .init(base: totals.regularSeconds * rate, overtimeCost: overtime, moyuCredit: moyuSeconds * rate,
                             settlementCredit: settled ? max(0, difference) * rate : 0)
            }
            return .init(base: (hourly ? totals.regularSeconds : normal) * rate,
                         credit: (hourly ? 0 : max(0, difference)) * rate, deduction: overtime)
        }
        totals.normalSeconds = normal
        totals.gross = amounts(at: shift.grossPerSecond)
        totals.takeHome = shift.takeHomePerSecond.map(amounts(at:))
        return totals
    }
}

struct PunchReminder {
    enum Kind: String {
        case clockIn, clockOut
    }

    let kind: Kind
    let day: String
    let minutes: Int
    let shiftStart: Date?

    var defaultsKey: String { "punchReminderDay.\(kind.rawValue)" }
}

enum PunchIssue: Error, Identifiable {
    case unavailable, salary, alreadyClockedIn, dayAlreadyClosed, noOpenShift, invalidTime
    case noPunchesToday, dayChanged, privacyLocked, invalidStartTime, noSettledPunchToday
    case closedPunchChanged, closedPunchStartDay, punchOverlap
    case closedPunchEndBeforeStart, closedPunchEndInFuture, closedPunchTooLong
    case backfillDayHasPunches
    case paidAnnualLeave, annualLeaveNeedsWorkday
    case invalidMoyuMinutes, moyuExceedsWorkedTime

    var id: Self { self }

    var message: String {
        switch self {
        case .invalidMoyuMinutes: return "请输入大于零的整分钟数。"
        case .moyuExceedsWorkedTime: return "补记时长不能超过今天尚未计入摸鱼的已工作时长。"
        case .unavailable: return "无法读取或保存本机打卡账本。请重启应用后重试。"
        case .salary: return "请先设置月薪和作息，并确保当月有应出勤日。"
        case .alreadyClockedIn: return "已有一笔上班打卡，请先结束这笔记录。"
        case .dayAlreadyClosed: return "今天已打卡下班并结算，下个工作日可以再次打卡。"
        case .noOpenShift: return "当前没有待下班的打卡记录。"
        case .invalidTime: return "请核对打卡时间与本机时钟。下班须晚于上班，且最多相隔 24 小时。"
        case .noPunchesToday: return "今天没有可以清除的打卡记录。"
        case .dayChanged: return "日期已变更，请重新查看今日记录。"
        case .privacyLocked: return "请先关闭隐私模式，再修改打卡记录。"
        case .invalidStartTime: return "请选择当班日期内、不晚于当前时间的上班时间。单次打卡最多 24 小时，且不可与上一笔重叠。"
        case .noSettledPunchToday: return "请先完成今天的下班打卡，再继续加班。"
        case .closedPunchChanged: return "这笔打卡已变更，请取消后重新打开修改。"
        case .closedPunchStartDay: return "上班时间须在这笔打卡所属的日期内。"
        case .closedPunchEndBeforeStart: return "下班时间须晚于上班时间。跨夜下班时请选择「次日」。"
        case .closedPunchEndInFuture: return "下班时间不能晚于当前时间。"
        case .closedPunchTooLong: return "上班和下班最多相隔 24 小时，请核对下班日期和时间。"
        case .punchOverlap: return "修改后的时间与另一笔打卡重叠，请调整上班或下班时间。"
        case .backfillDayHasPunches: return "当天已有打卡记录，请打开当天明细查看。"
        case .paidAnnualLeave: return "打卡时间与带薪年假冲突，请先调整时间或取消年假。"
        case .annualLeaveNeedsWorkday: return "带薪年假只能设置在原定工作日。"
        }
    }
}
