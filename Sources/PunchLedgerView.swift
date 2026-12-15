import SwiftUI

struct PunchDashboardView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var actions: RootActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var issue: PunchIssue?
    @State private var settlementRevision = 0
    @State private var startEditRevision = 0
    @Namespace private var punchGlassNamespace
    let now: Date
    let displayState: WorkDisplayState

    var body: some View {
        let ledger = store.punchLedger
        let calendar = ledger.calendar
        let active = ledger.active
        let overdue = active?.needsCorrection(at: now) == true
        let today = calendar.startOfDay(for: now)
        let last = ledger.shifts.last
        let day = ledger.displayDay(at: now)
        let todayIsLocked = ledger.isDayClosed(today)
        let todayIsAnnualLeave = ledger.annualLeave(on: today) != nil
        let showsSettlement = active == nil && ledger.isDayClosed(day)
        let period = store.payCycle(containing: now)
        let daily = ledger.totals(for: day, through: now)
        let dailyAmounts = daily.display(in: store.effectiveIncomeBasis).amounts
        let cycle = ledger.confirmedTotals(for: period, through: now)
        let punchMoyu = store.punchMoyuShift
        let showsScheduledIncome = displayState == .status(.beforeWork) || displayState == .status(.working)
        let state = status(active, totals: daily, overdue: overdue, calendar: calendar)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("打卡账本")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                HStack(spacing: 2) {
                    Text(state)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .help(state)
                    if active != nil && !overdue {
                        IconButton(symbol: "pencil", help: active?.overtimeContinuation == true ? "修改加班开始时间" : "修改上班时间") {
                            actions.editPunchStart { startEditRevision &+= 1 }
                        }
                    }
                }
                Spacer(minLength: 0)
                IconButton(symbol: "calendar", help: "打开打卡日历", accented: true,
                           action: actions.openPunchCalendar)
            }

            HStack(alignment: .top, spacing: 14) {
                let dayTitle = calendar.isDate(day, inSameDayAs: now) ? "今日" : PunchText.day(day, calendar)
                let preview = active != nil && !overdue && daily.normalSeconds != nil && daily.workedSeconds > 0
                let currentRule = last?.day != day || last?.tracksOvertimeCost == true
                let incomeTitle = currentRule ? "收入" : (preview ? "预计净收入" : "净收入")
                let showsDailyHourly = todayIsAnnualLeave || showsSettlement || (active != nil && !overdue)
                metric(dayTitle + incomeTitle, daily, hourly: false)
                metric(showsDailyHourly ? dayTitle + "等效时薪" : "本期等效时薪",
                       showsDailyHourly ? daily : cycle, hourly: true)
            }

            let hourly = last?.day == day && last?.accruesByHour == true
            let adjustments = PunchText.adjustmentDetail(dailyAmounts, deductionLabel: hourly ? "加班扣减" : "扣费")
            if !store.privacyMode && !adjustments.isEmpty {
                Text(adjustments)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            GlassGroup(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if punchMoyu != nil || (showsSettlement && day == today && last?.tracksOvertimeCost == true) {
                        MoyuCard(now: now, seconds: daily.moyuSeconds, amount: dailyAmounts.moyuCredit)
                    } else if displayState != .status(.restDay) && (showsScheduledIncome || displayState == .lunch || store.moyuRunning) {
                        MoyuCard(now: now, seconds: store.moyuSeconds,
                                 amount: showsScheduledIncome ? store.displayedIncome(store.moyuEarned) : nil)
                    }

                    MeetingTimerCard(seconds: store.todayMeetingSeconds,
                                     amount: store.privacyMode ? nil : store.todayMeetingCost)

                    WorkExpenseCard(amount: store.privacyMode ? nil : store.currentPayCycleExpenseTotal)
                }
            }

            let remainingWork = store.remainingTargetWorkDuration(at: now, dailyTotals: daily)
            let clockOutWarning = (remainingWork ?? 0) > 0
            GlassGroup(spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            issue = store.clockIn()
                        } label: {
                            let settled = todayIsLocked && active == nil
                            let label = todayIsAnnualLeave ? "今日带薪年假" :
                                (active?.overtimeContinuation == true ? "加班中" : (settled ? "今日已结算" : "上班打卡"))
                            Label(label, systemImage: settled ? "checkmark.circle" : "clock")
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PopoverActionButtonStyle(prominent: true))
                        .liquidGlassID("clockIn", in: punchGlassNamespace)
                        .frame(maxWidth: remainingWork != nil ? 116 : .infinity)
                        .disabled(active != nil || todayIsLocked || todayIsAnnualLeave || store.punchLedgerUnavailable || !store.isConfigured)

                        Button {
                            if overdue {
                                actions.openPunchLedger()
                            } else {
                                actions.confirmClockOut {
                                    issue = store.clockOut()
                                    if issue == nil { settlementRevision &+= 1 }
                                }
                            }
                        } label: {
                            Group {
                                if let remainingWork {
                                    let seconds = remainingWork.rounded(.up)
                                    let duration = Fmt.hms(seconds)
                                    let animate = !reduceMotion && !store.privacyMode
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        Label("下班打卡", systemImage: "rectangle.portrait.and.arrow.right")
                                            .fixedSize(horizontal: true, vertical: false)
                                        Text(duration)
                                            .font(Typo.number(11, weight: .medium))
                                            .monospacedDigit()
                                            .fixedSize(horizontal: true, vertical: false)
                                            .contentTransition(animate ? .numericText(value: seconds) : .identity)
                                            .animation(animate ? .snappy(duration: 0.28) : nil, value: duration)
                                            .accessibilityLabel(seconds > 0 ? "距设定工时还剩 \(duration)" : "已达到设定工时")
                                            .help("距设定工时的剩余时间")
                                    }
                                } else {
                                    Label(overdue ? "补签下班…" : "下班打卡", systemImage: "rectangle.portrait.and.arrow.right")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PopoverActionButtonStyle(prominent: true, warning: clockOutWarning))
                        .liquidGlassID("clockOut", in: punchGlassNamespace)
                        .disabled(active == nil || store.punchLedgerUnavailable)
                    }
                    .controlSize(.regular)
                    .padding(.top, 4)

                    if todayIsLocked && active == nil && !store.punchLedgerUnavailable {
                        Button {
                            issue = store.resumePunchOvertime()
                        } label: {
                            Label("突然继续开加", systemImage: "bolt")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PopoverActionButtonStyle())
                        .liquidGlassID("resumeOvertime", in: punchGlassNamespace)
                        .liquidGlassTransition(.materialize)
                    }
                }
            }
        }
        .alert(item: $issue) { issue in
            Alert(title: Text("打卡未保存"), message: Text(issue.message), dismissButton: .default(Text("好")))
        }
    }

    private func status(_ active: PunchShift?, totals: PunchTotals, overdue: Bool, calendar: Calendar) -> String {
        if store.punchLedgerUnavailable { return "本机账本暂不可用" }
        if overdue { return "已超过 24 小时，等待补签" }
        if totals.paidLeaveDays > 0 { return "带薪年假 · 正常日薪" }
        if let active {
            let phase: String
            if let lunch = active.lunch, now >= lunch.start && now < lunch.end {
                phase = "午休暂停"
            } else if active.overtimeContinuation == true {
                phase = totals.extraSeconds > 0 ? "已加班 \(Fmt.remaining(totals.extraSeconds))" : "加班计费中"
            } else if active.accruesByHour == true, let normal = active.normalSeconds, totals.workedSeconds >= normal {
                if active.tracksOvertimeCost == true {
                    let overtime = totals.extraSeconds
                    phase = overtime > 0 ? "已加班 \(Fmt.remaining(overtime))" : "收入已封顶"
                } else {
                    phase = "加班倒扣中"
                }
            } else {
                phase = "计费中"
            }
            let startTime = PunchText.time(active.start, calendar)
            let startLabel = active.overtimeContinuation == true ? startTime : "\(startTime) 上班"
            return "\(phase) · \(startLabel)"
        }
        if let end = store.punchLedger.displayedClosedShift(at: now)?.end {
            return "\(PunchText.time(end, calendar)) 已打卡下班"
        }
        return "等待上班打卡"
    }

    private func metric(_ label: String, _ totals: PunchTotals, hourly: Bool) -> some View {
        let visible = !store.privacyMode && !store.punchLedgerUnavailable
        let display = totals.display(in: store.effectiveIncomeBasis)
        let amount = visible ? (hourly ? display.effectiveHourly : display.amounts.earned) : nil
        let value = amount.map { Fmt.currency($0) + (hourly ? "/时" : "") }
        let animate = !reduceMotion && amount != nil
        let adjustment = visible && !hourly ? display.amounts.displayAdjustment : 0
        return VStack(alignment: .leading, spacing: 3) {
            Text(label + (visible && totals.hasPaidActivity && (!hourly || display.effectiveHourly != nil) ? " · " + display.basisTitle : ""))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(visible ? value ?? "—" : "••••")
                    .font(Typo.number(16, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(animate ? .numericText(value: amount ?? 0) : .identity)
                    .animation(animate ? .snappy(duration: 0.28) : nil, value: value)
                    .keyframeAnimator(initialValue: 0.0, trigger: settlementRevision) { digits, angle in
                        digits.rotation3DEffect(.degrees(animate ? angle : 0), axis: (x: 1, y: 0, z: 0))
                    } keyframes: { _ in
                        MoveKeyframe(-65.0)
                        CubicKeyframe(0.0, duration: 0.24)
                    }
                if abs(adjustment) >= 0.005 {
                    PunchReferenceAdjustment(amount: adjustment, includesSettlement: display.amounts.settlementCredit > 0)
                }
            }
            .keyframeAnimator(initialValue: 0.0, trigger: startEditRevision) { digits, angle in
                digits.rotation3DEffect(.degrees(animate && !hourly ? angle : 0), axis: (x: 1, y: 0, z: 0))
            } keyframes: { _ in
                MoveKeyframe(-75.0)
                LinearKeyframe(0.0, duration: 0.055)
                MoveKeyframe(-68.0)
                LinearKeyframe(0.0, duration: 0.055)
                MoveKeyframe(-54.0)
                CubicKeyframe(0.0, duration: 0.11)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct PunchLedgerSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var actions: RootActions
    @State private var showRules = false
    @State private var confirmClear = false
    @State private var dayToClear: Date?
    @State private var clearIssue: PunchIssue?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("打卡账本")
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("查看等效工资、实际工时和往期结算")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("随发薪日结算")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if store.privacyMode {
                HStack(spacing: 12) {
                    Label("打卡明细已隐藏", systemImage: "eye.slash")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("解锁", action: actions.togglePrivacy)
                        .liquidGlassButton(prominent: true)
                }
                .padding(14)
                .liquidGlassSurface(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                    fallbackFill: Color.primary.opacity(0.045))
            } else if store.punchLedgerUnavailable {
                Label(PunchIssue.unavailable.message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                TimelineView(.everyMinute) { _ in
                    records(at: Date())
                }
            }

            rules
        }
        .alert(item: $clearIssue) { issue in
            Alert(title: Text("无法清除打卡"), message: Text(issue.message), dismissButton: .default(Text("好")))
        }
    }

    private var rules: some View {
        DisclosureGroup("结算与计费说明", isExpanded: $showRules) {
            VStack(alignment: .leading, spacing: 7) {
                Text("账本按薪资设置里的发薪日分期，发薪日零点开启新一期。林子晋日按出勤安排和已同步的节假日、补班确定。若不足 5 个工作日，取最后一个工作日。整月无工作日则取月末。")
                Text("确认上班后从 0 元开始，按时薪累计，满每日净工时后收入封顶。摸鱼加成和加班成本按打卡时薪折算，合并为参考差额，正值显示绿色，负值显示红色。午休时段暂停计时，休息日主动打卡也使用同一工时标准。")
                Text("下班结算时，未做满的正常工时按时薪补到差额里。忘记打卡时，会以当天结束的零点自动下班，并结束摸鱼计时。")
                Text("当天结算后可点「突然继续开加」。加班从重新开始时计，离开的时间不计工时。")
                Text("等效时薪 =（工时收入 + 带符号的差额）÷ 实际工时。差额包含工时补足、摸鱼加成和加班成本。带薪年假按一天正常日薪计入结算，并从等效时薪中排除。缺少到手估算的账期按税前汇总。")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private func records(at now: Date) -> some View {
        let ledger = store.punchLedger
        let calendar = ledger.calendar
        let period = store.payCycle(containing: now)
        let completed = Dictionary(grouping: ledger.shifts.filter { $0.end != nil }) { store.payCycle(containing: $0.day) }
        let leaves = Dictionary(grouping: (ledger.annualLeaves ?? []).filter { $0.day <= now }) { store.payCycle(containing: $0.day) }
        let expenses = Dictionary(grouping: store.workExpenses.entries) { store.payCycle(containing: $0.day) }
        let history = Set(completed.keys).union(leaves.keys).union(expenses.keys).filter { $0 != period }.sorted { $0.start > $1.start }
        let today = calendar.startOfDay(for: now)

        return VStack(alignment: .leading, spacing: 20) {
            if ledger.hasPunches(on: today) {
                SettingsRow("今日打卡", detail: "清除后可以重新上班打卡。") {
                    Button("清除今日打卡…") {
                        dayToClear = today
                        confirmClear = true
                    }
                    .alert("清除今日打卡？", isPresented: $confirmClear, presenting: dayToClear) { day in
                        Button("取消", role: .cancel) {}
                        Button("清除今日打卡", role: .destructive) {
                            clearIssue = store.clearTodayPunches(for: day)
                        }
                    } message: { _ in
                        Text("今天的打卡时间、工时和结算金额将从账本中移除。清除后可重新打卡。")
                    }
                }
            }

            if let active = ledger.active {
                PunchCorrectionView(shift: active, now: now, calendar: calendar).id(active.id)
            }

            PunchPeriodView(period: period, shifts: completed[period] ?? [], annualLeaves: leaves[period] ?? [],
                            expenses: expenses[period] ?? [], calendar: calendar,
                            incomeBasis: store.effectiveIncomeBasis, current: true)
                .id(period)

            if !history.isEmpty {
                SettingsSection("往期结算") {
                    ForEach(history, id: \.self) { interval in
                        PunchPeriodView(period: interval, shifts: completed[interval] ?? [], annualLeaves: leaves[interval] ?? [],
                                        expenses: expenses[interval] ?? [], calendar: calendar,
                                        incomeBasis: store.effectiveIncomeBasis)
                        if interval != history.last { Divider() }
                    }
                }
            }
        }
    }
}

private struct PunchCorrectionView: View {
    @EnvironmentObject private var store: AppStore
    let shift: PunchShift
    let now: Date
    let calendar: Calendar
    @State private var end: Date
    @State private var confirmDiscard = false
    @State private var confirmEnd = false
    @State private var issue: PunchIssue?

    init(shift: PunchShift, now: Date, calendar: Calendar) {
        self.shift = shift
        self.now = now
        self.calendar = calendar
        let proposedEnd = shift.scheduled?.end ?? min(now, shift.latestEnd)
        _end = State(initialValue: proposedEnd > shift.start ? min(proposedEnd, now) : min(now, shift.latestEnd))
    }

    var body: some View {
        let latest = max(shift.start, min(now, shift.latestEnd))
        let startLabel = PunchText.day(shift.start, calendar) + " " + PunchText.time(shift.start, calendar)
        SettingsSection(shift.needsCorrection(at: now) ? "待补签" : "当前打卡") {
            Text("上班于 \(startLabel) · 可填写实际下班时间")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            DatePicker("实际下班时间", selection: $end, in: shift.start...latest, displayedComponents: [.date, .hourAndMinute])
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .padding(.vertical, 8)
            GlassGroup(spacing: 10) {
                HStack {
                    Button("作废本次打卡…") { confirmDiscard = true }
                    Spacer()
                    Button("保存下班时间") { confirmEnd = true }
                        .liquidGlassButton(prominent: true)
                        .disabled(end <= shift.start || end > latest)
                        .alert("确认保存下班时间？", isPresented: $confirmEnd) {
                            Button("取消", role: .cancel) {}
                            Button("确认下班") { issue = store.closePunchShift(at: end) }
                        } message: {
                            Text("保存后将按所选时间结算本段工时。")
                        }
                }
            }
        }
        .alert("作废本次打卡？", isPresented: $confirmDiscard) {
            Button("取消", role: .cancel) {}
            Button("作废打卡", role: .destructive) { issue = store.discardOpenPunchShift() }
        } message: {
            Text("这笔打卡及其临时计费会被移除。")
        }
        .alert(item: $issue) { issue in
            Alert(title: Text("打卡未保存"), message: Text(issue.message), dismissButton: .default(Text("好")))
        }
    }
}

private struct PunchPeriodView: View {
    let period: DateInterval
    let shifts: [PunchShift]
    let annualLeaves: [PaidAnnualLeave]
    let expenses: [WorkExpense]
    let calendar: Calendar
    let incomeBasis: IncomeBasis
    let current: Bool
    @State private var expanded: Bool

    init(period: DateInterval, shifts: [PunchShift], annualLeaves: [PaidAnnualLeave], expenses: [WorkExpense] = [],
         calendar: Calendar, incomeBasis: IncomeBasis, current: Bool = false) {
        self.period = period
        self.shifts = shifts
        self.annualLeaves = annualLeaves
        self.expenses = expenses
        self.calendar = calendar
        self.incomeBasis = incomeBasis
        self.current = current
        _expanded = State(initialValue: current)
    }

    var body: some View {
        let totals = PunchLedger.totals(shifts, annualLeaves: annualLeaves, through: period.end)
        let display = totals.display(in: incomeBasis)
        let days = Dictionary(grouping: shifts, by: \.day)
        let leaves = Dictionary(grouping: annualLeaves, by: \.day)
        let end = calendar.date(byAdding: .day, value: -1, to: period.end) ?? period.end
        let range = PunchText.day(period.start, calendar) + " – " + PunchText.day(end, calendar)

        if current {
            VStack(alignment: .leading, spacing: 18) {
                summary(range, totals: totals)
                if days.isEmpty && leaves.isEmpty {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("本期还没有已完成的打卡").fontWeight(.medium)
                            Text("在菜单栏打卡下班后，可在这里查看每日明细。")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "clock")
                            .font(.system(size: 17)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    DisclosureGroup(isExpanded: $expanded) {
                        dayTable(days, leaves: leaves, basis: display.basis)
                    } label: {
                        HStack {
                            Text("每日明细").fontWeight(.semibold)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text("\(Set(days.keys).union(leaves.keys).count) 天有记录")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            DisclosureGroup(isExpanded: $expanded) {
                metrics(totals)
                    .padding(.vertical, 8)
                dayTable(days, leaves: leaves, basis: display.basis)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(range)
                    Spacer(minLength: 0)
                    Text(display.basisTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(Fmt.currency(display.amounts.settledIncome))
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .monospacedDigit()
                .padding(.vertical, 8)
            }
        }
    }

    private func summary(_ range: String, totals: PunchTotals) -> some View {
        let close = calendar.dateComponents([.month, .day], from: period.end)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("本期汇总")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Label("\(close.month ?? 0) 月 \(close.day ?? 0) 日结算", systemImage: "calendar")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(range)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Divider()
            metrics(totals)
        }
        .padding(14)
        .liquidGlassSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                            fallbackFill: Color.primary.opacity(0.045))
    }

    private func metrics(_ totals: PunchTotals) -> some View {
        let display = totals.display(in: incomeBasis)
        let adjustment = PunchText.adjustmentDetail(display.amounts)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                metric(display.basisTitle + "结算收入", Fmt.currency(display.amounts.settledIncome))
                metric("折合时薪", display.effectiveHourly.map { Fmt.currency($0) } ?? "—")
                metric("实际工时", Fmt.hms(totals.workedSeconds))
            }
            if totals.paidLeaveDays > 0 {
                Text("带薪年假 \(totals.paidLeaveDays) 天 · \(Fmt.currency(display.amounts.paidLeave))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if !adjustment.isEmpty {
                Text(adjustment)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if abs(display.amounts.referenceAdjustment) >= 0.005 {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("摸鱼与加班参考差额").font(.system(size: 11)).foregroundStyle(.secondary)
                    PunchReferenceAdjustment(amount: display.amounts.referenceAdjustment)
                }
            }
            if !expenses.isEmpty {
                let expenseTotal = WorkExpenseLedger.rounded(expenses.reduce(0) { $0 + $1.amount })
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("自费上班支出（\(expenses.count) 笔 · 独立统计）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(Fmt.currency(expenseTotal))
                        .font(Typo.number(12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.referenceCost)
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value)
                .font(Typo.number(18))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func dayTable(_ days: [Date: [PunchShift]], leaves: [Date: [PaidAnnualLeave]], basis: IncomeBasis) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
            GridRow {
                Text("日期")
                Text("实际工时")
                Text("收入与差额").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 7)
            ForEach(Set(days.keys).union(leaves.keys).sorted(by: >), id: \.self) { day in
                let punches = days[day] ?? []
                let dayLeaves = leaves[day] ?? []
                let hourly = punches.first?.accruesByHour == true
                let daily = PunchLedger.totals(punches, annualLeaves: dayLeaves, through: period.end)
                let amounts = daily.display(in: basis).amounts
                let adjustment = PunchText.adjustmentDetail(amounts, deductionLabel: hourly ? "加班扣减" : "扣费")
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(PunchText.day(day, calendar))
                            .font(.system(size: 12, weight: .medium))
                        if !dayLeaves.isEmpty {
                            Text("带薪年假").font(.system(size: 11)).foregroundStyle(Theme.accentText)
                        }
                        if punches.contains(where: { $0.settlement == .midnight }) {
                            Text("零点自动结算")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Fmt.hms(daily.workedSeconds))
                            .accessibilityLabel("实际工时 \(Fmt.hms(daily.workedSeconds))")
                        if daily.workedSeconds > 0 || dayLeaves.isEmpty {
                            Text(PunchText.workTimeDetail(daily))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(Fmt.currency(amounts.earned))
                                .fontWeight(.semibold)
                                .accessibilityLabel((dayLeaves.isEmpty ? "工时收入 " : "年假工资 ") + Fmt.currency(amounts.earned))
                            if abs(amounts.displayAdjustment) >= 0.005 {
                                PunchReferenceAdjustment(amount: amounts.displayAdjustment,
                                                         includesSettlement: amounts.settlementCredit > 0)
                            }
                        }
                        if daily.normalSeconds != nil && daily.workedSeconds > 0 {
                            Text((hourly ? "工时收入 " : "正常日薪 ") + Fmt.currency(amounts.base))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        if !adjustment.isEmpty {
                            Text(adjustment)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.vertical, 8)
            }
        }
        .padding(.top, 5)
    }
}

private struct PunchReferenceAdjustment: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let amount: Double
    var includesSettlement = false

    var body: some View {
        let value = Fmt.referenceAmount(amount) ?? ""
        Text(value)
            .font(Typo.number(12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(amount > 0 ? Theme.referenceCredit : Theme.referenceCost)
            .contentTransition(reduceMotion ? .identity : .numericText(value: amount))
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: value)
            .accessibilityLabel(includesSettlement ? "结算与参考差额 \(value)" : "摸鱼与加班参考差额 \(value)")
            .help(includesSettlement ? "工时补足加上摸鱼加成，再减去加班成本" : "带薪摸鱼加成减去加班成本")
    }
}

enum PunchText {
    static func workTimeDetail(_ totals: PunchTotals) -> String {
        if let normal = totals.normalSeconds {
            return "正常 \(Fmt.hms(normal))"
        }
        return "班内 \(Fmt.hms(totals.regularSeconds))  ·  班外 \(Fmt.hms(totals.extraSeconds))"
    }

    static func adjustmentDetail(_ amounts: PunchTotals.Amounts, deductionLabel: String = "扣费") -> String {
        var details: [String] = []
        if amounts.credit > 0 { details.append("工时加计 +" + Fmt.currency(amounts.credit)) }
        if amounts.deduction > 0 { details.append(deductionLabel + " " + Fmt.currency(amounts.deduction)) }
        if amounts.settlementCredit > 0 { details.append("工时补足 +" + Fmt.currency(amounts.settlementCredit)) }
        return details.joined(separator: " · ")
    }

    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func time(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Fmt.clock((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}
