import AppKit
import SwiftUI

struct WorkExpenseCard: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var actions: RootActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let amount: Double?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.popoverCornerRadius, style: .continuous)
        let cardContent = HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("自费支出")
                    .font(Typo.strong(15))
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .frame(width: 75, alignment: .leading)
                metrics
                    .padding(.leading, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: actions.openWorkExpenseEditor) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 8)
                    Text("记账")
                }
            }
            .accessibilityLabel("记一笔自费上班支出")
            .buttonStyle(PopoverActionButtonStyle(prominent: true, compact: true))
            .disabled(!store.canRecordWorkExpense)
            .opacity(store.canRecordWorkExpense ? 1 : 0.45)
            .fixedSize()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)

        Group {
            if #available(macOS 26.0, *) {
                cardContent
                    .glassEffect(.clear, in: shape)
                    .background {
                        ZStack {
                            Theme.accent.opacity(0.03)
                            if !store.privacyMode {
                                Color(nsColor: .systemOrange).opacity(colorScheme == .dark ? 0.08 : 0.065)
                            }
                        }
                        .clipShape(shape)
                    }
            } else {
                cardContent
                    .background {
                        ZStack {
                            Theme.accent.opacity(0.04)
                            if !store.privacyMode {
                                Color(nsColor: .systemOrange).opacity(colorScheme == .dark ? 0.065 : 0.055)
                            }
                        }
                    }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
        }
        .help("独立记录本期自费上班支出，不影响打卡账本收入与等效时薪")
    }

    private var metrics: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("本期")
                .font(Typo.number(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            if let amount {
                let formattedAmount = Fmt.currency(amount)
                Text("·")
                    .font(Typo.tiny())
                    .foregroundStyle(Color.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
                Text(formattedAmount)
                    .font(Typo.number(16, weight: .bold))
                    .foregroundStyle(Theme.referenceCost)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: amount))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: formattedAmount)
                    .accessibilityLabel("本期自费上班支出 \(formattedAmount)")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

struct WorkExpensePopupView: View {
    static let width: CGFloat = 340
    static let height: CGFloat = 412

    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: Field?
    @Namespace private var categoryGlassNamespace
    @State private var category: WorkExpenseCategory = .commute
    @State private var amountText = ""
    @State private var noteText = ""
    @State private var issue: WorkExpenseIssue?
    @State private var lastSavedAmount: Double?

    let onChanged: () -> Void
    let close: () -> Void

    private enum Field: Hashable {
        case amount, note
    }

    private var parsedAmount: Double? {
        guard let value = SettingsDraft.amount(amountText) else { return nil }
        let rounded = WorkExpenseLedger.rounded(value)
        guard value.isFinite, rounded >= 0.01, Payroll.validAmount(rounded) else { return nil }
        return rounded
    }

    private var trimmedNote: String {
        noteText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        store.canRecordWorkExpense && parsedAmount != nil && trimmedNote.count <= WorkExpense.noteLimit
    }

    var body: some View {
        let now = Date()
        let calendar = store.punchLedger.calendar
        let today = calendar.startOfDay(for: now)
        let todayEntries = store.workExpenses(on: today)
        let todayTotal = store.workExpenseTotal(on: today)
        let cycleTotal = store.workExpenseTotal(in: store.payCycle(containing: now))
        let parts = calendar.dateComponents([.month, .day], from: today)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("记一笔自费上班支出")
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(parts.month ?? 0) 月 \(parts.day ?? 0) 日 · 本期累计 \(Fmt.currency(cycleTotal))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if store.privacyMode {
                Text("隐私模式下暂不可记录或查看支出明细。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    categoryPicker
                    amountInput
                    noteInput
                    statusLine
                    actionButtons
                }

                Divider()

                todayList(entries: todayEntries, total: todayTotal, calendar: calendar)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .background { LiquidGlassWindowBackground(style: .regular, cornerRadius: 16).ignoresSafeArea() }
        .tint(Theme.accent)
        .onAppear {
            DispatchQueue.main.async { focusedField = .amount }
        }
    }

    private var categoryPicker: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(WorkExpenseCategory.allCases) { item in
                    let selected = category == item
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            category = item
                            issue = nil
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 10, weight: .medium))
                            Text(item.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? Theme.accentText : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .liquidGlassPill(selected: selected,
                                         selectedOpacity: 0.30,
                                         fallbackCornerRadius: 8,
                                         fallbackSelectedStroke: Theme.accent.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .liquidGlassID(item, in: categoryGlassNamespace)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var amountInput: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("¥")
                .font(Typo.number(18, weight: .semibold))
                .foregroundStyle(Theme.referenceCost)
                .accessibilityHidden(true)
            TextField("金额", text: $amountText, prompt: Text("0.00"))
                .textFieldStyle(.plain)
                .font(Typo.number(24, weight: .semibold))
                .monospacedDigit()
                .focused($focusedField, equals: .amount)
                .accessibilityLabel("支出金额")
                .onChange(of: amountText) { _, _ in
                    issue = nil
                    lastSavedAmount = nil
                }
                .onSubmit {
                    if canSubmit { submit() }
                    else { focusedField = .note }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassSurface(.clear,
                            tint: focusedField == .amount ? Theme.accent.opacity(0.08) : nil,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                            fallbackFill: Color.primary.opacity(0.05))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focusedField == .amount ? Theme.accent.opacity(0.65) : Color.primary.opacity(0.10),
                              lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var noteInput: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("支出详情", text: $noteText, prompt: Text("支出详情（可选），例如：地铁通勤、美式咖啡"))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($focusedField, equals: .note)
                .accessibilityLabel("支出详情")
                .onChange(of: noteText) { _, _ in
                    issue = nil
                    lastSavedAmount = nil
                }
                .onSubmit { if canSubmit { submit() } }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassSurface(.clear,
                                    tint: trimmedNote.count > WorkExpense.noteLimit
                                        ? Theme.referenceCost.opacity(0.10)
                                        : (focusedField == .note ? Theme.accent.opacity(0.08) : nil),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                    fallbackFill: Color.primary.opacity(0.05))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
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
    }

    @ViewBuilder
    private var statusLine: some View {
        if let issue {
            Text(issue.message)
                .font(.system(size: 11))
                .foregroundStyle(Theme.referenceCost)
                .fixedSize(horizontal: false, vertical: true)
        } else if trimmedNote.count > WorkExpense.noteLimit {
            Text(WorkExpenseIssue.noteTooLong.message)
                .font(.system(size: 11))
                .foregroundStyle(Theme.referenceCost)
        } else if let lastSavedAmount {
            Label("已记入 \(Fmt.currency(lastSavedAmount))", systemImage: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.referenceCredit)
        }
    }

    private var actionButtons: some View {
        GlassGroup(spacing: 10) {
            HStack(spacing: 8) {
                Button("完成", action: close)
                    .liquidGlassButton()
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(action: submit) {
                    Label("记一笔", systemImage: "plus")
                }
                .liquidGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
    }

    private func todayList(entries: [WorkExpense], total: Double, calendar: Calendar) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("今日已记")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(entries.isEmpty ? "暂无支出" : "\(entries.count) 笔 · \(Fmt.currency(total))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if entries.isEmpty {
                Text("记下的支出会自动归入今天和当前发薪周期，可在打卡日历中随时查看。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(entries) { entry in
                            HStack(spacing: 9) {
                                Image(systemName: entry.category.symbol)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.accentText)
                                    .frame(width: 24, height: 24)
                                    .liquidGlassSurface(.regular, tint: Theme.accent.opacity(0.18),
                                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                                                        fallbackFill: Theme.accentBg)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.displayTitle)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(entry.note.isEmpty
                                         ? PunchText.time(entry.date, calendar)
                                         : "\(entry.category.title) · \(PunchText.time(entry.date, calendar))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(Fmt.currency(entry.amount))
                                    .font(Typo.number(13, weight: .semibold))
                                    .foregroundStyle(Theme.referenceCost)
                                    .monospacedDigit()
                                    .fixedSize()

                                IconButton(symbol: "xmark", help: "删除这笔支出") {
                                    delete(entry)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .liquidGlassSurface(.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                                                fallbackFill: Color.primary.opacity(0.045))
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .liquidScrollEdge(.vertical)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func submit() {
        guard let amount = parsedAmount else {
            issue = .invalidAmount
            return
        }
        let error = store.addWorkExpense(amount: amount, category: category, note: noteText)
        if let error {
            issue = error
            return
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            lastSavedAmount = amount
            amountText = ""
            noteText = ""
            issue = nil
        }
        focusedField = .amount
        onChanged()
    }

    private func delete(_ entry: WorkExpense) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            issue = store.deleteWorkExpense(id: entry.id)
            if issue == nil { lastSavedAmount = nil }
        }
        if issue == nil { onChanged() }
    }
}
