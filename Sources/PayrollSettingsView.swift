import SwiftUI

struct PayrollSettingsView: View {
    @Binding var draft: PayrollDraft
    let estimate: PayrollResult?
    let period: (year: Int, month: Int)
    @State private var contributionsExpanded = false
    @State private var taxExpanded = false
    @State private var historyExpanded = false

    var body: some View {
        if draft.values.enabled {
            SettingsSection("扣缴明细") {
                VStack(alignment: .leading, spacing: 10) {
                    if draft.values.city == .custom {
                        note("可展开五险一金缴费，选择城市参考或填写工资条上的参数。")
                    }
                    DisclosureGroup("五险一金缴费", isExpanded: $contributionsExpanded) { contributions }
                    Divider()
                    DisclosureGroup("个税与专项附加扣除", isExpanded: $taxExpanded) { taxDeductions }
                    Divider()
                    DisclosureGroup("本年累计工资与已缴税", isExpanded: $historyExpanded) { withholdingHistory }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var contributions: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRow("缴费参考", detail: "城市预设会替换下方缴费参数。") {
                Picker("缴费参考", selection: Binding(
                    get: { draft.values.city },
                    set: { draft.selectCity($0) }
                )) {
                    ForEach(PayrollCity.allCases) { city in Text(city.title).tag(city) }
                }
                .labelsHidden()
                .frame(width: 138)
            }
            if draft.values.city != .custom {
                note("2026 年下半年缴费参考，公积金比例先填 5%。请按工资条核对各项基数和费率。")
            } else {
                note("可按工资条填入各项基数和比例。基数留空按月薪估算，单位比例留空表示未填写。")
            }
            ForEach(Contribution.allCases) { kind in
                contribution(kind)
                Divider()
            }
            SettingsRow("公积金税前扣除基数上限", detail: "税前扣除按合规基数和 12% 比例上限计算。") {
                optionalMoney("公积金税前扣除基数上限", \.housingTaxBaseLimit, placeholder: "按缴存基数")
            }
        }
        .padding(.vertical, 8)
    }

    private func contribution(_ kind: Contribution) -> some View {
        let payment = estimate?.payments.first { $0.id == kind }
        return DisclosureGroup {
            VStack(spacing: 0) {
                entry("缴费基数", binding: optional(\PayrollSettings.[kind].base), placeholder: "按月薪")
                Divider()
                entry("基数下限", binding: optional(\PayrollSettings.[kind].minimum), placeholder: "不限")
                Divider()
                entry("基数上限", binding: optional(\PayrollSettings.[kind].maximum), placeholder: "不限")
                Divider()
                if !kind.employerOnly {
                    entry("个人比例 %", binding: amount(\PayrollSettings.[kind].employeePercent))
                    Divider()
                    entry("个人固定额 ¥", binding: amount(\PayrollSettings.[kind].employeeFixed))
                    Divider()
                }
                entry("单位比例 %", binding: optional(\PayrollSettings.[kind].employerPercent), placeholder: "未填写")
            }
            .padding(.vertical, 6)
        } label: {
            HStack(spacing: 8) {
                Text(kind.title)
                Spacer()
                Text(kind.employerOnly ? "个人免缴" : "个人 " + currency(payment?.employee))
                Text("单位 " + currency(payment?.employer))
            }
            .font(.system(size: 12))
            .monospacedDigit()
        }
    }

    private var taxDeductions: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow("当年在本单位任职起月", detail: "连续任职跨年，选择 1 月。") {
                monthPicker("当年在本单位任职起月", selection: $draft.values.employmentMonth, months: 1...12)
            }
            Divider()
            SettingsRow("直接扣除全年基本减除费用", detail: "符合直接扣除 ¥60,000 的预扣条件时开启。") {
                Toggle("直接扣除全年基本减除费用", isOn: $draft.values.upfrontAnnualAllowance)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            section("每月专项附加扣除")
            note("填入已分摊的可扣除额。住房贷款利息与住房租金只填一项。")
            deductionRows([
                ("3 岁以下婴幼儿照护", \.deductions.infantCare),
                ("子女教育", \.deductions.childEducation),
                ("继续教育", \.deductions.continuingEducation),
                ("住房贷款利息", \.deductions.housingLoan),
                ("住房租金", \.deductions.housingRent),
                ("赡养老人", \.deductions.elderCare)
            ])
            section("每月其他扣除与减免")
            deductionRows([
                ("个人养老金", \.deductions.personalPension),
                ("其他依法扣除", \.deductions.other),
                ("免税收入", \.deductions.exemptIncome),
                ("减免税额", \.deductions.taxCredit)
            ])
            section("年度汇算预估")
            SettingsRow("大病医疗年度可扣除额", detail: "填写已核算的合规扣除额，仅用于年度估算。") {
                money("大病医疗年度可扣除额", \.deductions.seriousIllnessAnnual)
            }
            SettingsRow("全年工资薪金个税", detail: "后续月份按当前工资和扣缴参数估算。") {
                Text(currency(estimate?.projectedAnnualTax)).monospacedDigit()
            }
        }
        .padding(.vertical, 8)
    }

    private var withholdingHistory: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow("使用工资条累计数据", detail: "填入本单位本年截至指定月份的累计数据。") {
                Toggle("使用工资条累计数据", isOn: $draft.values.useHistory)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .onChange(of: draft.values.useHistory) { _, enabled in
                        if enabled && draft.values.history.year == 0 {
                            draft.values.history.year = period.year
                            draft.values.history.month = period.month - 1
                        }
                    }
            }
            if draft.values.useHistory {
                SettingsRow("累计到") {
                    HStack(spacing: 5) {
                        Picker("累计年份", selection: $draft.values.history.year) {
                            ForEach(Array(Set([period.year, period.year - 1, draft.values.history.year])).sorted(),
                                    id: \.self) { year in Text(String(year) + " 年").tag(year) }
                        }
                        .labelsHidden().frame(width: 85)
                        monthPicker("累计月份", selection: $draft.values.history.month, months: 0...11)
                    }
                }
                if estimate?.usedHistory == false {
                    note("使用本年度任职期间、当前月之前的累计数据。")
                }
                deductionRows([
                    ("累计计税收入（扣除免税收入）", \.history.taxableIncome),
                    ("累计扣除（不含基本减除费用及个人养老金）", \.history.deductions),
                    ("累计已扣除个人养老金", \.history.personalPension),
                    ("累计减免税额", \.history.taxCredit),
                    ("累计已预扣个税", \.history.withheld)
                ])
            }
        }
        .padding(.vertical, 8)
    }

    private func deductionRows(_ fields: [(String, WritableKeyPath<PayrollSettings, Double>)]) -> some View {
        ForEach(fields.indices, id: \.self) { index in
            let field = fields[index]
            SettingsRow(field.0) { money(field.0, field.1) }
            Divider()
        }
    }

    private func monthPicker(_ label: String, selection: Binding<Int>, months: ClosedRange<Int>) -> some View {
        Picker(label, selection: selection) {
            ForEach(months, id: \.self) { month in
                Text(month == 0 ? "尚无累计" : "\(month) 月").tag(month)
            }
        }
        .labelsHidden().frame(width: 86)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 12).padding(.bottom, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func money(_ label: String, _ path: WritableKeyPath<PayrollSettings, Double>) -> some View {
        moneyField(label, binding: amount(path), placeholder: "0")
    }

    private func optionalMoney(_ label: String, _ path: WritableKeyPath<PayrollSettings, Double?>,
                               placeholder: String) -> some View {
        moneyField(label, binding: optional(path), placeholder: placeholder)
    }

    private func moneyField(_ label: String, binding: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 4) {
            Text("¥").foregroundStyle(.secondary)
            TextField(label, text: binding, prompt: Text(placeholder))
                .accessibilityLabel(label)
                .monospacedDigit().multilineTextAlignment(.trailing)
                .frame(width: 100)
        }
    }

    private func entry(_ label: String, binding: Binding<String>, placeholder: String = "0") -> some View {
        SettingsRow(label) {
            TextField(label, text: binding, prompt: Text(placeholder))
                .accessibilityLabel(label)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 100)
        }
    }

    private func amount(_ path: WritableKeyPath<PayrollSettings, Double>) -> Binding<String> {
        Binding(get: { draft[amount: path] }, set: { draft[amount: path] = $0 })
    }

    private func optional(_ path: WritableKeyPath<PayrollSettings, Double?>) -> Binding<String> {
        Binding(get: { draft[optionalAmount: path] }, set: { draft[optionalAmount: path] = $0 })
    }

    private func currency(_ value: Double?) -> String {
        value.map { "¥" + Fmt.money($0) } ?? "—"
    }
}

struct PayrollEstimateView: View {
    let estimate: PayrollResult?
    let period: (year: Int, month: Int)

    var body: some View {
        IncomePreviewSection(
            title: "\(String(period.year)) 年 \(period.month) 月到手测算",
            detail: estimate?.usedHistory == true ? "含已填累计数据" : "按当前工资推算",
            values: [
                ("个人缴费", currency(estimate?.personalTotal)),
                ("本月预扣个税", currency(estimate?.monthlyTax))
            ],
            total: ("预计到手", currency(estimate?.takeHome))
        )
    }

    private func currency(_ value: Double?) -> String {
        value.map { "¥" + Fmt.money($0) } ?? "—"
    }
}
