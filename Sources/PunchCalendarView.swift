import AppKit
import SwiftUI

struct PunchCalendarView: View {
    static let width: CGFloat = 620
    static let height: CGFloat = 556

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var actions: RootActions
    @State private var monthDate: Date?
    @State private var selectedDay: Date?
    @State private var summaryDay: Date?
    @Namespace private var headerGlassNamespace

    private let weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    fileprivate static let estimatedTakeHomeHelp = "缺少到手记录的班次，按打卡月份和当前薪资、扣缴设置补算。"

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            let calendar = store.punchLedger.calendar
            let today = calendar.startOfDay(for: now)
            if let currentMonth = calendar.dateInterval(of: .month, for: today) {
                let month = monthDate.flatMap { calendar.dateInterval(of: .month, for: $0) } ?? currentMonth

                VStack(alignment: .leading, spacing: 16) {
                    monthHeader(month: month, current: currentMonth, calendar: calendar)

                    if store.privacyMode {
                        notice("打卡明细已隐藏", detail: "解锁隐私模式后可查看打卡时间和金额。", symbol: "eye.slash") {
                            Button("解锁", action: actions.togglePrivacy)
                                .liquidGlassButton(prominent: true)
                        }
                    } else if store.punchLedgerUnavailable {
                        notice("暂时无法查看打卡日历", detail: PunchIssue.unavailable.message,
                               symbol: "exclamationmark.circle") { EmptyView() }
                    } else {
                        let payday = store.resolvedPayday(inMonthOf: month.start)
                        let anchor = summaryDay ?? (month == currentMonth ? today : payday)
                        let period = store.payCycle(containing: anchor)
                        let firstDay = min(month.start, period.start)
                        let lastDay = max(month.end, period.end)
                        let shifts = store.punchLedger.shifts.filter { $0.day >= firstDay && $0.day < lastDay }
                        let leaves = (store.punchLedger.annualLeaves ?? []).filter { $0.day >= firstDay && $0.day < lastDay }
                        let expenses = store.workExpenses.entries.filter { $0.day >= firstDay && $0.day < lastDay }
                        let estimates = store.punchShiftsWithEstimatedTakeHome(shifts)
                        let days = Dictionary(grouping: estimates.shifts.filter { $0.day >= month.start && $0.day < month.end }, by: \.day)
                        VStack(spacing: 9) {
                            monthGrid(month: month, today: today, payday: payday, days: days, annualLeaves: leaves, now: now,
                                      calendar: calendar, basis: store.effectiveIncomeBasis, estimatedStarts: estimates.estimatedStarts)
                            legend
                        }
                        cycleSummary(period: period, shifts: estimates.shifts, annualLeaves: leaves, expenses: expenses, now: now,
                                     calendar: calendar, estimatedStarts: estimates.estimatedStarts,
                                     isCurrent: period == store.payCycle(containing: today))
                    }

                    footer
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(width: Self.width, height: Self.height)
            }
        }
        .background { LiquidGlassWindowBackground(style: .regular, cornerRadius: 16).ignoresSafeArea() }
        .overlay(alignment: .topTrailing) {
            DailyAdviceOrb()
                .padding(.trailing, 24)
                .padding(.top, 14)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
        }
        .tint(Theme.accent)
        .onChange(of: store.privacyMode) { _, _ in selectedDay = nil }
    }

    private func monthHeader(month: DateInterval, current: DateInterval, calendar: Calendar) -> some View {
        let parts = calendar.dateComponents([.year, .month], from: month.start)
        return HStack(alignment: .center, spacing: 12) {
            Text(verbatim: "\(parts.year ?? 0) 年 \(parts.month ?? 0) 月")
                .font(.system(size: 26, weight: .semibold))
                .monospacedDigit()
                .accessibilityAddTraits(.isHeader)
            Spacer()
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    Button("今天") {
                        selectedDay = nil
                        summaryDay = nil
                        monthDate = nil
                    }
                    .liquidGlassButton()
                    .help("回到本月")
                    .accessibilityLabel("回到本月")
                    .disabled(month == current && summaryDay == nil)

                    HStack(spacing: 2) {
                        monthArrow(-1, month: month, current: current, calendar: calendar)
                            .liquidGlassUnion(id: "monthNav", namespace: headerGlassNamespace)
                        monthArrow(1, month: month, current: current, calendar: calendar)
                            .liquidGlassUnion(id: "monthNav", namespace: headerGlassNamespace)
                    }
                }
            }
        }
    }

    private func monthArrow(_ direction: Int, month: DateInterval, current: DateInterval, calendar: Calendar) -> some View {
        let title = direction < 0 ? "上个月" : "下个月"
        return Button {
            selectedDay = nil
            summaryDay = nil
            let destination = calendar.date(byAdding: .month, value: direction, to: month.start)
            monthDate = destination == current.start ? nil : destination
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: 16)
        }
        .liquidGlassButton()
        .help(title)
        .accessibilityLabel(title)
    }

    private func monthGrid(month: DateInterval, today: Date, payday: Date, days: [Date: [PunchShift]],
                           annualLeaves: [PaidAnnualLeave], now: Date,
                           calendar: Calendar, basis: IncomeBasis, estimatedStarts: Set<Date>) -> some View {
        let leading = (calendar.component(.weekday, from: month.start) + 5) % 7
        let dates = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - leading, to: month.start) }
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 1), count: 7)
        let radius: CGFloat = 10
        let shape = UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius,
                                           bottomTrailingRadius: radius, topTrailingRadius: radius)

        return VStack(spacing: 6) {
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(weekdays, id: \.self) { title in
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 10)
                }
            }

            LazyVGrid(columns: columns, spacing: 1) {
                ForEach(Array(dates.enumerated()), id: \.element) { index, date in
                    let inMonth = date >= month.start && date < month.end
                    let punches = days[date] ?? []
                    let leave = inMonth ? annualLeaves.first { $0.day == date } : nil
                    let day = PunchCalendarDay(date: date, shifts: punches, now: now, calendar: calendar,
                                               basis: basis,
                                               isWorkday: store.isWorkday(date, calendar: calendar), isPayday: date == payday,
                                               hasEstimatedTakeHome: punches.contains { estimatedStarts.contains($0.start) },
                                               annualLeave: leave,
                                               totals: PunchLedger.totals(punches, annualLeaves: leave.map { [$0] } ?? [], through: now))
                    if inMonth {
                        let outline = UnevenRoundedRectangle(
                            topLeadingRadius: index == 0 ? radius : 0,
                            bottomLeadingRadius: index == dates.count - columns.count ? radius : 0,
                            bottomTrailingRadius: index == dates.count - 1 ? radius : 0,
                            topTrailingRadius: index == columns.count - 1 ? radius : 0
                        )
                        PunchCalendarCell(day: day, isToday: date == today, selected: selectedDay == date, outline: outline) {
                            summaryDay = date
                            selectedDay = selectedDay == date ? nil : date
                        }
                        .popover(isPresented: selection(for: date), attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
                            if !store.privacyMode && !store.punchLedgerUnavailable {
                                PunchCalendarDayDetail(day: day) {
                                    selectedDay = nil
                                    actions.openPunchLedger()
                                }
                            }
                        }
                    } else {
                        PunchCalendarCellContent(day: day, isToday: false, outsideMonth: true)
                            .accessibilityHidden(true)
                    }
                }
            }
            .background {
                shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    .background(Color.primary.opacity(0.07), in: shape)
            }
            .clipShape(shape)
        }
    }

    private func selection(for date: Date) -> Binding<Bool> {
        Binding(get: { selectedDay == date && !store.privacyMode }, set: { presented in
            if !presented && selectedDay == date { selectedDay = nil }
        })
    }

    private var legend: some View {
        HStack(spacing: 12) {
            Text("等效时薪 ÷ 正常时薪")
                .foregroundStyle(.secondary)
            ForEach(PunchHourlyBand.allCases, id: \.self) { band in
                legendItem(band.title, color: band.color, opacity: band.tintOpacity)
                    .accessibilityLabel("\(band.colorName)，\(band.title)")
            }
            Spacer(minLength: 8)
            legendItem("发薪日", color: Theme.accent, opacity: 0.13, outlined: true)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
    }

    private func legendItem(_ label: String, color: Color, opacity: Double, outlined: Bool = false) -> some View {
        HStack(spacing: 5) {
            let shape = RoundedRectangle(cornerRadius: 2)
            shape.fill(color.opacity(opacity))
                .overlay { shape.strokeBorder(color.opacity(outlined ? 0.75 : 0.38)) }
                .frame(width: 11, height: 11)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private func cycleSummary(period: DateInterval, shifts: [PunchShift], annualLeaves: [PaidAnnualLeave],
                              expenses: [WorkExpense], now: Date, calendar: Calendar,
                              estimatedStarts: Set<Date>, isCurrent: Bool) -> some View {
        let punches = shifts.filter { $0.day >= period.start && $0.day < period.end }
        let completed = punches.filter { $0.end != nil }
        let leaves = annualLeaves.filter { $0.day >= period.start && $0.day < period.end }
        let periodExpenses = expenses.filter { $0.day >= period.start && $0.day < period.end }
        let expenseTotal = WorkExpenseLedger.rounded(periodExpenses.reduce(0) { $0 + $1.amount })
        let totals = PunchLedger.totals(completed, annualLeaves: leaves, through: now)
        let hasSettlement = totals.hasPaidActivity
        let grossIncome = hasSettlement ? Fmt.currency(totals.gross.settledIncome) : "—"
        let takeHomeIncome = totals.takeHome.map { Fmt.currency($0.settledIncome) }
        let hasEstimates = hasSettlement && takeHomeIncome != nil && completed.contains { estimatedStarts.contains($0.start) }
        let lastDay = calendar.startOfDay(for: period.end.addingTimeInterval(-1))
        let range = PunchText.day(period.start, calendar) + " – " + PunchText.day(lastDay, calendar)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isCurrent ? "本期汇总" : "发薪周期汇总")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if totals.paidLeaveDays > 0 {
                    Text("带薪年假 \(totals.paidLeaveDays) 天")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(range)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 10) {
                summaryMetric("已结算 · 税前", grossIncome)
                Divider().frame(height: 25)
                summaryMetric(hasEstimates ? "已结算 · 补算到手" : "已结算 · 估算到手",
                              hasSettlement ? (takeHomeIncome ?? "记录不全") : "—")
                    .help(hasEstimates ? Self.estimatedTakeHomeHelp : "")
                Divider().frame(height: 25)
                summaryMetric("已结算工时", hasSettlement ? Fmt.hms(totals.workedSeconds) : "—")
                Divider().frame(height: 25)
                summaryMetric("有打卡记录", "\(Set(punches.map(\.day)).count) 天")
                Divider().frame(height: 25)
                summaryMetric("自费支出", expenseTotal > 0 ? Fmt.currency(expenseTotal) : "—",
                              valueColor: expenseTotal > 0 ? Theme.referenceCost : .primary)
                    .help(periodExpenses.isEmpty ? "本期暂无自费上班支出"
                          : "本期共 \(periodExpenses.count) 笔自费上班支出（独立统计）")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .liquidGlassSurface(.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                            fallbackFill: Color.primary.opacity(0.045))
    }

    private func summaryMetric(_ title: String, _ value: String, valueColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.85)
            Text(value).font(Typo.number(16)).monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func notice<Controls: View>(_ title: String, detail: String, symbol: String,
                                        @ViewBuilder controls: () -> Controls) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 25)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 16, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            controls().padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .liquidGlassSurface(.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                            fallbackFill: Color.primary.opacity(0.035))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if !store.privacyMode && !store.punchLedgerUnavailable {
                Text("点日期查看打卡详情")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: actions.openPunchLedger) {
                Label("发薪周期明细", systemImage: "list.bullet.rectangle")
            }
            .liquidGlassButton()
            .controlSize(.small)
            .font(.system(size: 12, weight: .medium))
        }
    }
}

private extension PunchHourlyBand {
    var title: String {
        switch self {
        case .below75: return "低于 75%"
        case .from75: return "75% 至未满 90%"
        case .from90: return "90% 及以上"
        }
    }

    var colorName: String {
        switch self {
        case .below75: return "红色"
        case .from75: return "黄色"
        case .from90: return "绿色"
        }
    }

    var color: Color {
        switch self {
        case .below75: return Color(nsColor: .systemRed)
        case .from75: return Color(nsColor: .systemYellow)
        case .from90: return Color(nsColor: .systemGreen)
        }
    }

    var tintOpacity: Double { self == .from75 ? 0.16 : 0.12 }
}

private struct PunchCalendarDay {
    let date: Date
    let shifts: [PunchShift]
    let now: Date
    let calendar: Calendar
    let basis: IncomeBasis
    let isWorkday: Bool
    let isPayday: Bool
    let hasEstimatedTakeHome: Bool
    let annualLeave: PaidAnnualLeave?
    let totals: PunchTotals

    var dayNumber: Int { calendar.component(.day, from: date) }
    var title: String {
        let weekday = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        return "\(calendar.component(.month, from: date)) 月 \(dayNumber) 日 · \(weekday[calendar.component(.weekday, from: date) - 1])"
    }
    var active: PunchShift? { shifts.last.flatMap { $0.end == nil ? $0 : nil } }
    var needsCorrection: Bool { active?.needsCorrection(at: now) == true }
    var isBillingToday: Bool { active != nil && !needsCorrection && calendar.isDate(date, inSameDayAs: now) }
    var state: String {
        if annualLeave != nil { return totals.paidLeaveDays > 0 ? "带薪年假" : "带薪年假 · 已安排" }
        if needsCorrection { return "待补签" }
        if active != nil { return "计费中" }
        if shifts.isEmpty { return date > calendar.startOfDay(for: now) ? "尚未到这一天" : "无打卡记录" }
        return "已结算"
    }
    var indicator: Color { needsCorrection ? Theme.referenceCost : Theme.accent }
    var display: PunchTotals.Display { totals.display(in: basis) }
    var hourlyBand: PunchHourlyBand? { needsCorrection ? nil : PunchHourlyBand(display: display, shifts: shifts) }
    var amountTitle: String { active == nil ? "结算收入" : "当前收入" }
    var isMissingSelectedTakeHome: Bool { basis == .takeHome && totals.takeHome == nil }

    func amount(_ amounts: PunchTotals.Amounts) -> Double {
        active == nil || needsCorrection ? amounts.settledIncome : amounts.earned
    }

    func updated(through time: Date) -> Self {
        Self(date: date, shifts: shifts, now: time, calendar: calendar, basis: basis,
             isWorkday: isWorkday, isPayday: isPayday, hasEstimatedTakeHome: hasEstimatedTakeHome,
             annualLeave: annualLeave,
             totals: PunchLedger.totals(shifts, annualLeaves: annualLeave.map { [$0] } ?? [], through: time))
    }

    func punchTime(_ time: Date) -> String {
        let clock = PunchText.time(time, calendar)
        if calendar.isDate(time, inSameDayAs: date) { return clock }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: date),
           calendar.isDate(time, inSameDayAs: tomorrow) { return "次日 \(clock)" }
        return "\(PunchText.day(time, calendar)) \(clock)"
    }
}

private struct PunchCalendarCell: View {
    let day: PunchCalendarDay
    let isToday: Bool
    let selected: Bool
    let outline: UnevenRoundedRectangle
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let display = day.display
        let band = day.hourlyBand
        let basisTitle = display.basis == .takeHome && day.hasEstimatedTakeHome ? "补算到手" : display.basisTitle
        let income = day.isMissingSelectedTakeHome ? "无到手记录" : "\(basisTitle) \(Fmt.currency(day.amount(display.amounts)))"
        let amount = day.totals.hasPaidActivity && day.active == nil
            ? "，\(income)" : ""
        let hourlyRange = band.map { "，等效时薪占正常时薪：\($0.title)" } ?? ""
        Button(action: action) {
            PunchCalendarCellContent(day: day, isToday: isToday, emphasized: selected || hovering,
                                     selected: selected, band: band)
                .overlay {
                    if selected || day.isPayday {
                        outline.strokeBorder(Theme.accent.opacity(selected ? 1 : 0.75), lineWidth: selected ? 1.5 : 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(day.title + (isToday ? "，今天" : "") + (day.isPayday ? "，发薪日" : ""))
        .accessibilityValue(day.state + amount + hourlyRange)
        .accessibilityHint("显示当天打卡详情")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PunchCalendarCellContent: View {
    let day: PunchCalendarDay
    let isToday: Bool
    var emphasized = false
    var selected = false
    var outsideMonth = false
    var band: PunchHourlyBand?

    var body: some View {
        let tint = Color(nsColor: .textBackgroundColor).opacity(outsideMonth ? 0.07 : (day.isWorkday ? 0.33 : 0.20))
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Group {
                    if isToday {
                        Text("\(day.dayNumber)")
                            .font(.system(size: 13, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(minWidth: 22, minHeight: 20, alignment: .center)
                            .liquidGlassSurface(.regular, tint: Theme.accent, in: Capsule(),
                                                fallbackFill: Theme.actionBackground)
                    } else {
                        Text("\(day.dayNumber)")
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(outsideMonth || !day.isWorkday ? .secondary : .primary)
                            .frame(minWidth: 21, minHeight: 20, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
                if day.isPayday {
                    if let band {
                        Circle().fill(band.color).frame(width: 5, height: 5).padding(.trailing, 3)
                            .accessibilityHidden(true)
                    }
                    Text("发薪")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accentText)
                        .fixedSize()
                } else if day.annualLeave != nil {
                    Text("年假")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accentText)
                } else if !day.shifts.isEmpty {
                    Circle().fill(day.indicator).frame(width: 5, height: 5).accessibilityHidden(true)
                }
            }
            if day.active != nil {
                Text(day.state)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(day.needsCorrection ? Theme.referenceCost : Theme.accentText)
            } else if day.annualLeave != nil && (day.isPayday || !day.totals.hasPaidActivity) {
                Text(day.isPayday ? "年假" : "已安排")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.accentText)
            } else if day.totals.hasPaidActivity {
                let display = day.display
                let amount = Fmt.currency(day.amount(display.amounts))
                let prefix = display.basis == .takeHome && day.hasEstimatedTakeHome ? "≈" : ""
                Text(day.isMissingSelectedTakeHome ? "无到手记录" : prefix + amount)
                    .font(Typo.number(11, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.top, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 49, alignment: .topLeading)
        .background {
            tint.overlay {
                if day.isPayday || day.annualLeave != nil { Theme.accent.opacity(0.13) }
                else if let band { band.color.opacity(band.tintOpacity) }
            }
        }
        .overlay {
            if emphasized { Color.primary.opacity(selected ? 0.07 : 0.04).allowsHitTesting(false) }
        }
    }
}

private struct PunchCalendarDayDetail: View {
    let day: PunchCalendarDay
    let openLedger: () -> Void
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingShift: PunchShift?
    @State private var editingExpense: WorkExpense?
    @State private var addingExpense = false
    @State private var addingPunch = false
    @State private var backfillToCancel: PunchShift?
    @State private var actionIssue: PunchIssue?
    @State private var expenseIssue: WorkExpenseIssue?

    private var showsForm: Bool {
        editingShift != nil || editingExpense != nil || addingExpense || addingPunch || backfillToCancel != nil
    }

    var body: some View {
        let isMeetingToday = store.meetingRunning && day.calendar.isDate(day.date, inSameDayAs: day.now)
        if day.isBillingToday || isMeetingToday {
            TimelineView(.periodic(from: day.date, by: 1)) { timeline in
                details(day.updated(through: max(day.now, timeline.date)))
            }
        } else {
            details(day)
        }
    }

    private func details(_ day: PunchCalendarDay) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 4) {
                Text(day.title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                let status = day.shifts.isEmpty && day.annualLeave == nil ? (day.isWorkday ? "工作日" : "休息日") : day.state
                let backfilled = day.shifts.contains { $0.isBackfilled == true }
                Text((day.isPayday ? "发薪日 · " : "") + status + (backfilled ? " · 补卡" : ""))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(day.needsCorrection ? Theme.referenceCost : .secondary)
            }

            ZStack(alignment: .topLeading) {
                if showsForm {
                    VStack(alignment: .leading, spacing: 13) {
                        Divider()
                        editor
                    }
                    .transition(.opacity.combined(with: .offset(y: 5)))
                } else {
                    daySummary(day)
                        .transition(.opacity.combined(with: .offset(y: 5)))
                }
            }
        }
        .padding(16)
        .frame(width: 312, alignment: .leading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showsForm)
    }

    @ViewBuilder
    private var editor: some View {
        if let shift = backfillToCancel {
            Text("取消这笔补卡？")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("这笔补卡和对应的工时与收入将从账本中移除。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GlassGroup(spacing: 8) {
                HStack {
                    Spacer()
                    Button("返回") { backfillToCancel = nil }
                        .liquidGlassButton()
                    Button("确认取消补卡", role: .destructive) {
                        actionIssue = store.cancelBackfill(shift)
                        backfillToCancel = nil
                    }
                    .liquidGlassButton(prominent: true, tint: Theme.referenceCost)
                }
            }
        } else if addingPunch {
            PunchCalendarShiftEditor(title: "补卡", day: day.date, calendar: day.calendar,
                                     start: scheduledTime(store.startMinutes), end: scheduledTime(store.endMinutes),
                                     isNew: true, close: { addingPunch = false }) { start, end in
                store.backfillPunch(on: day.date, start: start, end: end)
            }
        } else if let shift = editingShift, let end = shift.end {
            PunchCalendarShiftEditor(title: shift.overtimeContinuation == true ? "修改续加班时间" : "修改打卡时间",
                                     day: shift.day, calendar: day.calendar, start: shift.start, end: end,
                                     close: { editingShift = nil }) { start, end in
                store.editClosedPunch(shift, start: start, end: end)
            }
        } else if addingExpense {
            PunchCalendarExpenseEditor(close: { addingExpense = false }) { amount, category, note in
                store.addWorkExpense(amount: amount, category: category, note: note, on: day.date)
            }
        } else if let expense = editingExpense {
            PunchCalendarExpenseEditor(expense: expense, close: { editingExpense = nil }) { amount, category, note in
                store.updateWorkExpense(id: expense.id, amount: amount, category: category, note: note)
            }
            .id(expense.id)
        }
    }

    private func daySummary(_ day: PunchCalendarDay) -> some View {
        let totals = day.totals
        let display = day.display
        let amounts = display.amounts
        let incomeTitle = day.needsCorrection ? "已结算收入" : day.amountTitle
        let grossIncome = day.amount(totals.gross)
        let takeHomeIncome = totals.takeHome.map(day.amount)
        return VStack(alignment: .leading, spacing: 13) {
            if let leave = day.annualLeave {
                Divider()
                let booked = totals.paidLeaveDays > 0
                let title = booked ? "年假工资" : "预计年假工资"
                VStack(spacing: 7) {
                    detailLine(title + " · 税前", Fmt.currency(leave.gross), prominent: true, valueColor: Theme.accentText)
                    detailLine(title + " · 估算到手", leave.takeHome.map(Fmt.currency) ?? "未记录", prominent: leave.takeHome != nil)
                    detailLine("实际工时", Fmt.hms(0))
                }
                Text(booked ? "已按一天正常日薪计入发薪周期。" : "到当天后，按一天正常日薪计入发薪周期。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button("取消年假") { updateAnnualLeave(false, on: day.date) }
                    .liquidGlassButton()
            } else if day.shifts.isEmpty {
                GlassGroup(spacing: 8) {
                    HStack {
                        Text(day.state).font(.system(size: 13)).foregroundStyle(.secondary)
                        Spacer()
                        if day.date <= day.calendar.startOfDay(for: day.now) {
                            Button { addingPunch = true } label: { Label("补卡", systemImage: "plus") }
                                .liquidGlassButton()
                        }
                        if day.isWorkday {
                            Button("设为带薪年假") { updateAnnualLeave(true, on: day.date) }
                                .liquidGlassButton()
                        }
                    }
                    .padding(.vertical, 5)
                }
            } else {
                Divider()
                punchTimes
                if day.needsCorrection {
                    Text("补签下班时间后即可结算未完成的打卡。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("去补签…", action: openLedger).liquidGlassButton()
                }
            }

            if let actionIssue {
                Text(actionIssue.message)
                    .font(.system(size: 11)).foregroundStyle(Theme.referenceCost)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            VStack(spacing: 7) {
                if totals.workedSeconds > 0 {
                    detailLine(incomeTitle + " · 税前", Fmt.currency(grossIncome),
                               prominent: true, valueColor: Theme.accentText, animatedAmount: grossIncome)
                    let takeHomeTitle = day.hasEstimatedTakeHome && takeHomeIncome != nil ? "补算到手" : "估算到手"
                    detailLine(incomeTitle + " · " + takeHomeTitle, takeHomeIncome.map(Fmt.currency) ?? "未记录",
                               prominent: takeHomeIncome != nil,
                               valueColor: takeHomeIncome == nil ? .secondary : .primary,
                               animatedAmount: takeHomeIncome)
                        .help(takeHomeTitle == "补算到手" ? PunchCalendarView.estimatedTakeHomeHelp : "")
                    detailLine(day.needsCorrection ? "已结算工时" : "实际工时", Fmt.hms(totals.workedSeconds))
                    if let hourly = display.effectiveHourly {
                        detailLine("等效时薪", Fmt.currency(hourly) + "/时", animatedAmount: hourly)
                    }
                    if amounts.settlementCredit >= 0.005 {
                        detailLine("工时补足（已计入结算）", "+" + Fmt.currency(amounts.settlementCredit))
                    }
                    if totals.moyuSeconds > 0 {
                        let duration = Fmt.hms(totals.moyuSeconds)
                        let credit = Fmt.referenceAmount(amounts.moyuCredit)
                        detailLine("带薪摸鱼", credit ?? duration, valueColor: Theme.referenceCredit,
                                   animatedAmount: credit.map { _ in amounts.moyuCredit },
                                   prefix: credit.map { _ in duration + "  ·  " })
                    }
                    if let cost = Fmt.referenceAmount(-amounts.overtimeCost) {
                        detailLine("加班成本", cost, valueColor: Theme.referenceCost, animatedAmount: -amounts.overtimeCost)
                    } else if let deduction = Fmt.referenceAmount(-amounts.deduction) {
                        detailLine("扣减（已计入收入）", deduction, valueColor: Theme.referenceCost,
                                   animatedAmount: -amounts.deduction)
                    }
                }
                let meetingSeconds = store.meetingSeconds(on: day.date, through: day.now)
                detailLine("垃圾会议时长", Fmt.hms(meetingSeconds))
                let dayExpenses = store.workExpenses(on: day.date)
                let dayExpenseTotal = store.workExpenseTotal(on: day.date)
                HStack(alignment: .center, spacing: 6) {
                    Text("自费上班支出")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button {
                        expenseIssue = nil
                        addingExpense = true
                    } label: {
                        Label("添加", systemImage: "plus")
                    }
                    .liquidGlassButton()
                    .controlSize(.mini)
                    .disabled(!store.canRecordWorkExpense)
                    .help(store.canRecordWorkExpense ? "为这一天添加自费上班支出" : WorkExpenseIssue.unavailable.message)
                    .accessibilityLabel("为这一天添加自费上班支出")
                    Spacer(minLength: 0)
                    Text(Fmt.currency(dayExpenseTotal))
                        .font(Typo.number(12))
                        .monospacedDigit()
                        .foregroundStyle(dayExpenses.isEmpty ? .primary : Theme.referenceCost)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .accessibilityLabel("自费上班支出 \(Fmt.currency(dayExpenseTotal))")
                }
                if let expenseIssue {
                    Text(expenseIssue.message)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.referenceCost)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !dayExpenses.isEmpty {
                    expenseRows(dayExpenses, calendar: day.calendar)
                }
            }
        }
    }

    @ViewBuilder
    private func expenseRows(_ entries: [WorkExpense], calendar: Calendar) -> some View {
        let content = VStack(spacing: 5) {
            ForEach(entries) { entry in
                HStack(spacing: 7) {
                    Image(systemName: entry.category.symbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.accentText)
                        .frame(width: 18, height: 18)
                        .background(Theme.accentBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.displayTitle)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(entry.note.isEmpty
                             ? PunchText.time(entry.date, calendar)
                             : "\(entry.category.title) · \(PunchText.time(entry.date, calendar))")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Fmt.currency(entry.amount))
                        .font(Typo.number(11.5, weight: .semibold))
                        .foregroundStyle(Theme.referenceCost)
                        .monospacedDigit()
                        .fixedSize()
                    GlassGroup(spacing: 6) {
                        HStack(spacing: 3) {
                            IconButton(symbol: "pencil", help: "修改这笔支出") {
                                expenseIssue = nil
                                editingExpense = entry
                            }
                            IconButton(symbol: "xmark", help: "删除这笔支出") {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                    expenseIssue = store.deleteWorkExpense(id: entry.id)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .liquidGlassSurface(.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                    fallbackFill: Color.primary.opacity(0.045))
            }
        }
        if entries.count > 3 {
            ScrollView { content }
                .liquidScrollEdge(.vertical)
                .frame(height: 112)
        } else {
            content
        }
    }

    private func updateAnnualLeave(_ enabled: Bool, on date: Date) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            actionIssue = store.setPaidAnnualLeave(on: date, enabled: enabled)
        }
    }

    private func scheduledTime(_ minutes: Int) -> Date {
        day.calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day.date) ?? day.date
    }

    private var punchTimes: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("上班打卡").frame(maxWidth: .infinity, alignment: .leading)
                Text("下班打卡").frame(maxWidth: .infinity, alignment: .leading)
                if punchActionWidth > 0 { Color.clear.frame(width: punchActionWidth, height: 0) }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            if day.shifts.count > 2 {
                ScrollView { punchRows }
                    .liquidScrollEdge(.vertical)
                    .frame(height: 112)
            } else {
                punchRows
            }
        }
    }

    private var punchActionWidth: CGFloat {
        let closed = day.shifts.filter { $0.end != nil }
        if closed.contains(where: { $0.isBackfilled == true }) { return 140 }
        return closed.isEmpty ? 0 : 62
    }

    private var punchRows: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(day.shifts) { shift in
                HStack(alignment: .top, spacing: 8) {
                    punchColumn(day.punchTime(shift.start), note: shift.overtimeContinuation == true ? "续加班" : nil)
                        .accessibilityLabel((shift.overtimeContinuation == true ? "续加班" : "上班") + " \(day.punchTime(shift.start))")
                    punchColumn(shift.end.map(day.punchTime) ?? "—",
                                note: shift.settlement == .midnight ? "零点自动结算" : (shift.end == nil ? "未打卡" : nil))
                        .accessibilityLabel(shift.end.map {
                            (shift.settlement == .midnight ? "自动结算 " : "下班 ") + day.punchTime($0)
                        } ?? "未打卡下班")
                    if punchActionWidth > 0 {
                        GlassGroup(spacing: 6) {
                            HStack(spacing: 5) {
                                if shift.end != nil {
                                    Button {
                                        editingShift = shift
                                    } label: {
                                        Label("修改", systemImage: "pencil")
                                    }
                                    .help("修改打卡时间")
                                    .accessibilityLabel("修改 \(day.punchTime(shift.start)) 开始的打卡时间")
                                    if shift.isBackfilled == true {
                                        Button("取消补卡…") { backfillToCancel = shift }
                                    }
                                } else {
                                    Color.clear.frame(height: 0)
                                }
                            }
                            .liquidGlassButtonStyle()
                            .controlSize(.small)
                            .fixedSize()
                            .frame(width: punchActionWidth, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func punchColumn(_ time: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(time).font(Typo.number(15)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let note { Text(note).font(.system(size: 10)).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func detailLine(_ label: String, _ value: String, prominent: Bool = false,
                            valueColor: Color = .primary, animatedAmount: Double? = nil, prefix: String? = nil) -> some View {
        let animate = day.isBillingToday && !reduceMotion && animatedAmount != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if let prefix { Text(prefix) }
                Text(value)
                    .contentTransition(animate ? .numericText(value: animatedAmount ?? 0) : .identity)
                    .animation(animate ? .snappy(duration: 0.28) : nil, value: value)
            }
            .font(Typo.number(prominent ? 18 : 12))
            .monospacedDigit()
            .foregroundStyle(valueColor)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PunchCalendarShiftEditor: View {
    @State private var start: Date
    @State private var end: Date
    @State private var endDay: Date
    @State private var issue: String?

    let title: String
    let day: Date
    let originalStart: Date
    let originalEnd: Date
    let calendar: Calendar
    let isNew: Bool
    let close: () -> Void
    let saveTimes: (Date, Date) -> PunchIssue?

    init(title: String, day: Date, calendar: Calendar, start: Date, end: Date, isNew: Bool = false,
         close: @escaping () -> Void, saveTimes: @escaping (Date, Date) -> PunchIssue?) {
        self.title = title
        self.day = day
        originalStart = start
        originalEnd = end
        self.calendar = calendar
        self.isNew = isNew
        self.close = close
        self.saveTimes = saveTimes
        _start = State(initialValue: start)
        _end = State(initialValue: end)
        _endDay = State(initialValue: calendar.startOfDay(for: end))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("上班时间").accessibilityHidden(true)
                    DatePicker("上班时间", selection: $start, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                GridRow {
                    Text("下班时间").accessibilityHidden(true)
                    HStack(spacing: 8) {
                        DatePicker("下班时间", selection: $end, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                        Picker("下班日期", selection: $endDay) {
                            ForEach(endDays, id: \.self) { day in
                                Text(endDayLabel(day)).tag(day)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            .datePickerStyle(.stepperField)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .environment(\.locale, Locale(identifier: "zh_CN"))

            Text(issue ?? (isNew ? "请核对实际上下班时间。补卡按当前薪资、扣缴和作息设置结算。"
                                  : "保存后会重新计算当天工时、收入和等效时薪。"))
                .font(.system(size: 11))
                .foregroundStyle(issue == nil ? Color.secondary : Theme.referenceCost)
                .fixedSize(horizontal: false, vertical: true)

            GlassGroup(spacing: 8) {
                HStack {
                    Spacer()
                    Button("取消", action: close)
                        .liquidGlassButton()
                    Button("保存", action: save)
                        .liquidGlassButton(prominent: true)
                        .disabled(!isNew && revisedStart == originalStart && revisedEnd == originalEnd)
                }
            }
        }
        .onChange(of: start) { issue = nil }
        .onChange(of: end) { issue = nil }
        .onChange(of: endDay) { issue = nil }
    }

    private var revisedStart: Date? { revisedTime(start, on: day, original: originalStart) }
    private var revisedEnd: Date? { revisedTime(end, on: endDay, original: originalEnd) }

    private var endDays: [Date] {
        let first = calendar.startOfDay(for: day)
        let last = (revisedStart ?? originalStart).addingTimeInterval(PunchShift.maximumDuration)
        var days = Set([first, endDay, calendar.startOfDay(for: originalEnd)])
        if let next = calendar.date(byAdding: .day, value: 1, to: first) { days.insert(next) }
        days.insert(calendar.startOfDay(for: last))
        return days.sorted()
    }

    private func endDayLabel(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: day) { return "当天" }
        if let next = calendar.date(byAdding: .day, value: 1, to: day),
           calendar.isDate(date, inSameDayAs: next) { return "次日" }
        return PunchText.day(date, calendar)
    }

    private func revisedTime(_ time: Date, on day: Date, original: Date) -> Date? {
        let hour = calendar.component(.hour, from: time)
        let minute = calendar.component(.minute, from: time)
        // 未改动的字段保留原打卡记录的秒数。
        if calendar.isDate(original, inSameDayAs: day),
           hour == calendar.component(.hour, from: original), minute == calendar.component(.minute, from: original) {
            return original
        }
        guard let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day, matchingPolicy: .strict),
              calendar.isDate(date, inSameDayAs: day) else { return nil }
        return date
    }

    private func save() {
        guard let revisedStart, let revisedEnd else {
            issue = "所选日期没有这个时间，请调整后再保存。"
            return
        }
        if let error = saveTimes(revisedStart, revisedEnd) {
            issue = error.message
        } else {
            close()
        }
    }
}

private struct PunchCalendarExpenseEditor: View {
    let expense: WorkExpense?
    let close: () -> Void
    let saveExpense: (Double, WorkExpenseCategory, String) -> WorkExpenseIssue?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: Field?
    @Namespace private var categoryGlassNamespace
    @State private var category: WorkExpenseCategory
    @State private var amountText: String
    @State private var noteText: String
    @State private var issue: String?

    private enum Field: Hashable {
        case amount, note
    }

    init(expense: WorkExpense? = nil, close: @escaping () -> Void,
         saveExpense: @escaping (Double, WorkExpenseCategory, String) -> WorkExpenseIssue?) {
        self.expense = expense
        self.close = close
        self.saveExpense = saveExpense
        _category = State(initialValue: expense?.category ?? .commute)
        _amountText = State(initialValue: expense.map { SettingsDraft.amountText($0.amount) } ?? "")
        _noteText = State(initialValue: expense?.note ?? "")
    }

    private var isNew: Bool { expense == nil }

    private var parsedAmount: Double? {
        guard let value = SettingsDraft.amount(amountText) else { return nil }
        let rounded = WorkExpenseLedger.rounded(value)
        guard value.isFinite, rounded >= 0.01, Payroll.validAmount(rounded) else { return nil }
        return rounded
    }

    private var trimmedNote: String {
        noteText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasChanges: Bool {
        guard let expense else { return true }
        return parsedAmount != expense.amount || category != expense.category || trimmedNote != expense.note
    }

    private var canSave: Bool {
        parsedAmount != nil && trimmedNote.count <= WorkExpense.noteLimit && hasChanges
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(isNew ? "添加自费支出" : "修改自费支出")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)

            GlassGroup(spacing: 6) {
                HStack(spacing: 5) {
                    ForEach(WorkExpenseCategory.allCases) { item in
                        let selected = category == item
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                category = item
                                issue = nil
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 9.5, weight: .medium))
                                Text(item.title)
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? Theme.accentText : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .liquidGlassPill(selected: selected,
                                             selectedOpacity: 0.30,
                                             fallbackCornerRadius: 7,
                                             fallbackSelectedStroke: Theme.accent.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .liquidGlassID(item, in: categoryGlassNamespace)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(Typo.number(15, weight: .semibold))
                    .foregroundStyle(Theme.referenceCost)
                    .accessibilityHidden(true)
                TextField("金额", text: $amountText, prompt: Text("0.00"))
                    .textFieldStyle(.plain)
                    .font(Typo.number(18, weight: .semibold))
                    .monospacedDigit()
                    .focused($focusedField, equals: .amount)
                    .accessibilityLabel("支出金额")
                    .onChange(of: amountText) { _, _ in issue = nil }
                    .onSubmit { if canSave { save() } }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .liquidGlassSurface(.clear,
                                tint: focusedField == .amount ? Theme.accent.opacity(0.08) : nil,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous),
                                fallbackFill: Color.primary.opacity(0.05))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(focusedField == .amount ? Theme.accent.opacity(0.65) : Color.primary.opacity(0.10),
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            }

            VStack(alignment: .leading, spacing: 3) {
                TextField("支出详情", text: $noteText, prompt: Text("支出详情（可选）"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($focusedField, equals: .note)
                    .accessibilityLabel("支出详情")
                    .onChange(of: noteText) { _, _ in issue = nil }
                    .onSubmit { if canSave { save() } }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .liquidGlassSurface(.clear,
                                        tint: trimmedNote.count > WorkExpense.noteLimit
                                            ? Theme.referenceCost.opacity(0.10)
                                            : (focusedField == .note ? Theme.accent.opacity(0.08) : nil),
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous),
                                        fallbackFill: Color.primary.opacity(0.05))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                trimmedNote.count > WorkExpense.noteLimit
                                    ? Theme.referenceCost.opacity(0.75)
                                    : (focusedField == .note ? Theme.accent.opacity(0.65) : Color.primary.opacity(0.10)),
                                lineWidth: 1
                            )
                            .allowsHitTesting(false)
                    }
                if trimmedNote.count > WorkExpense.noteLimit - 12 {
                    Text("\(trimmedNote.count)/\(WorkExpense.noteLimit)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(trimmedNote.count > WorkExpense.noteLimit ? Theme.referenceCost : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            let hint = issue ?? (trimmedNote.count > WorkExpense.noteLimit
                                 ? WorkExpenseIssue.noteTooLong.message
                                 : (isNew ? "添加后会归入当天和所属发薪周期的自费支出统计。"
                                          : "保存后会更新当天和所属发薪周期的自费支出统计。"))
            let hasError = issue != nil || trimmedNote.count > WorkExpense.noteLimit
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(hasError ? Theme.referenceCost : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GlassGroup(spacing: 8) {
                HStack {
                    Spacer()
                    Button("取消", action: close)
                        .liquidGlassButton()
                    Button(isNew ? "添加" : "保存", action: save)
                        .liquidGlassButton(prominent: true)
                        .disabled(!canSave)
                }
            }
        }
        .onAppear {
            DispatchQueue.main.async { focusedField = .amount }
        }
    }

    private func save() {
        guard let amount = parsedAmount else {
            issue = WorkExpenseIssue.invalidAmount.message
            return
        }
        if let error = saveExpense(amount, category, noteText) {
            issue = error.message
        } else {
            close()
        }
    }
}
