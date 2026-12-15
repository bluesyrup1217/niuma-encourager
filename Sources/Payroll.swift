import Foundation

enum IncomeBasis: String, CaseIterable, Identifiable {
    case gross, takeHome

    var id: Self { self }
    var title: String { self == .gross ? "税前" : "到手" }
}

enum PayrollCity: String, Codable, CaseIterable, Identifiable {
    case custom, beijing, shanghai, guangzhou, foshan, shenzhen

    var id: Self { self }
    var title: String {
        switch self {
        case .custom: return "自定义"
        case .beijing: return "北京"
        case .shanghai: return "上海"
        case .guangzhou: return "广州"
        case .foshan: return "佛山（统账结合）"
        case .shenzhen: return "深圳（一档医保）"
        }
    }
}

enum Contribution: String, Codable, CaseIterable, Identifiable {
    case pension, medical, unemployment, injury, maternity, housing

    var id: Self { self }
    var employerOnly: Bool { self == .injury || self == .maternity }
    var title: String {
        switch self {
        case .pension: return "养老保险"
        case .medical: return "医疗保险"
        case .unemployment: return "失业保险"
        case .injury: return "工伤保险"
        case .maternity: return "生育保险"
        case .housing: return "住房公积金"
        }
    }
}

struct ContributionRule: Codable, Equatable {
    var base: Double?
    var minimum: Double?
    var maximum: Double?
    var employeePercent = 0.0
    var employeeFixed = 0.0
    var employerPercent: Double?

    var isValid: Bool {
        let amounts = [base, minimum, maximum, employeeFixed].compactMap { $0 }
        let rates = [employeePercent, employerPercent].compactMap { $0 }
        return amounts.allSatisfy(Payroll.validAmount) && rates.allSatisfy { (0...100).contains($0) }
            && (maximum.map { (minimum ?? 0) <= $0 } ?? true)
    }

    func effectiveBase(for salary: Double) -> Double {
        min(max(base ?? salary, minimum ?? 0), maximum ?? .infinity)
    }
}

struct TaxDeductions: Codable, Equatable {
    var infantCare = 0.0
    var childEducation = 0.0
    var continuingEducation = 0.0
    var housingLoan = 0.0
    var housingRent = 0.0
    var elderCare = 0.0
    var seriousIllnessAnnual = 0.0
    var personalPension = 0.0
    var other = 0.0
    var exemptIncome = 0.0
    var taxCredit = 0.0

    var monthly: Double {
        infantCare + childEducation + continuingEducation + housingLoan + housingRent + elderCare + other
    }

    var isValid: Bool {
        [infantCare, childEducation, continuingEducation, housingLoan, housingRent, elderCare,
         seriousIllnessAnnual, personalPension, other, exemptIncome, taxCredit].allSatisfy(Payroll.validAmount)
            && (housingLoan == 0 || housingRent == 0)
    }
}

struct WithholdingHistory: Codable, Equatable {
    var year = 0
    var month = 0
    var taxableIncome = 0.0
    var deductions = 0.0
    var personalPension = 0.0
    var taxCredit = 0.0
    var withheld = 0.0

    var isValid: Bool {
        (0...11).contains(month) && (2000...9999).contains(year)
            && [taxableIncome, deductions, personalPension, taxCredit, withheld].allSatisfy(Payroll.validAmount)
    }
}

struct PayrollSettings: Codable, Equatable {
    var enabled = false
    var city = PayrollCity.custom
    var contributions: [Contribution: ContributionRule] = [:]
    var housingTaxBaseLimit: Double?
    var deductions = TaxDeductions()
    var employmentMonth = 1
    var upfrontAnnualAllowance = false
    var useHistory = false
    var history = WithholdingHistory()

    subscript(_ kind: Contribution) -> ContributionRule {
        get { contributions[kind] ?? ContributionRule() }
        set { contributions[kind] = newValue }
    }

    var isValid: Bool {
        !enabled || ((1...12).contains(employmentMonth)
            && contributions.values.allSatisfy(\.isValid)
            && (housingTaxBaseLimit.map(Payroll.validAmount) ?? true)
            && deductions.isValid
            && (!useHistory || history.isValid))
    }

    mutating func selectCity(_ city: PayrollCity) {
        self.city = city
        guard city != .custom else { return }
        let pension: (Double, Double)
        let medical: (Double, Double)
        let unemployment: (Double, Double?)
        let housing: (Double, Double)
        let unemploymentRate: Double
        switch city {
        case .custom: return
        case .beijing:
            pension = (7270, 36348)
            medical = pension
            unemployment = pension
            housing = (2540, 36348)
            unemploymentRate = 0.5
        case .shanghai:
            pension = (7546, 37731)
            medical = pension
            unemployment = pension
            housing = (2740, 37731)
            unemploymentRate = 0.5
        case .guangzhou:
            pension = (5521, 27603)
            medical = (6234, 31170)
            unemployment = (2680, 41697)
            housing = (2680, 41697)
            unemploymentRate = 0.2
        case .foshan:
            // 单位医保费率 5.5% 含生育 1%，下方按险种拆分为 4.5% 和 1%。
            pension = (5521, 27603)
            medical = (4669, 9660)
            unemployment = (2300, 31395)
            housing = (2300, 31395)
            unemploymentRate = 0.2
        case .shenzhen:
            pension = (5521, 27603)
            medical = (6727, 33633)
            unemployment = (2700, 48471)
            housing = (2520, 48471)
            unemploymentRate = 0.2
        }
        contributions = [
            .pension: ContributionRule(minimum: pension.0, maximum: pension.1, employeePercent: 8, employerPercent: 16),
            .medical: ContributionRule(minimum: medical.0, maximum: medical.1, employeePercent: 2,
                                       employeeFixed: city == .beijing ? 3 : 0,
                                       employerPercent: city == .guangzhou || city == .shenzhen ? 6
                                           : city == .foshan ? 4.5 : nil),
            .unemployment: ContributionRule(minimum: unemployment.0, maximum: unemployment.1,
                                            employeePercent: unemploymentRate, employerPercent: 1 - unemploymentRate),
            .injury: ContributionRule(),
            .maternity: ContributionRule(minimum: medical.0, maximum: medical.1,
                                         employerPercent: city == .guangzhou ? 0.85 : city == .foshan ? 1 : nil),
            .housing: ContributionRule(minimum: housing.0, maximum: housing.1, employeePercent: 5, employerPercent: 5)
        ]
        housingTaxBaseLimit = housing.1
    }
}

struct PayrollResult {
    struct Payment: Identifiable {
        let id: Contribution
        let base: Double
        let employee: Double
        let employer: Double?
    }

    let payments: [Payment]
    let personalTotal: Double
    let taxableSoFar: Double
    let monthlyTax: Double
    let takeHome: Double
    let projectedAnnualTax: Double
    let usedHistory: Bool
}

enum Payroll {
    static func validAmount(_ value: Double) -> Bool {
        value.isFinite && (0...1_000_000_000_000).contains(value)
    }

    static func tax(on taxable: Double) -> Double {
        let brackets: [(limit: Double, rate: Double, deduction: Double)] = [
            (36_000, 0.03, 0), (144_000, 0.10, 2520), (300_000, 0.20, 16920),
            (420_000, 0.25, 31920), (660_000, 0.30, 52920), (960_000, 0.35, 85920),
            (.infinity, 0.45, 181920)
        ]
        let bracket = brackets.first { taxable <= $0.limit } ?? brackets[6]
        return money(max(0, taxable * bracket.rate - bracket.deduction))
    }

    static func estimate(gross: Double, settings: PayrollSettings, year: Int, month: Int) -> PayrollResult {
        let payments = Contribution.allCases.map { kind in
            let rule = settings[kind]
            let base = gross > 0 ? rule.effectiveBase(for: gross) : 0
            let employee = kind.employerOnly || gross == 0 ? 0 : money(base * rule.employeePercent / 100 + rule.employeeFixed)
            return PayrollResult.Payment(id: kind, base: base, employee: employee,
                                         employer: rule.employerPercent.map { money(base * $0 / 100) })
        }
        let housing = payments.first { $0.id == .housing }!
        let housingTaxBase = min(housing.base, settings.housingTaxBaseLimit ?? housing.base)
        let eligibleHousing = money(housingTaxBase * 0.12)
        let housingTaxFraction = housing.base > 0 ? housingTaxBase / housing.base : 0
        let personalTotal = money(payments.reduce(0) { $0 + $1.employee })
        let employeeHousingDeduction = min(money(housing.employee * housingTaxFraction), eligibleHousing)
        let employerHousing = housing.employer ?? 0
        let employerHousingDeduction = min(money(employerHousing * housingTaxFraction), eligibleHousing)
        let statutoryDeduction = personalTotal - housing.employee + employeeHousingDeduction
        let deductions = settings.deductions
        let taxableIncome = max(0, gross - deductions.exemptIncome) + employerHousing - employerHousingDeduction
        let monthlyDeduction = statutoryDeduction + deductions.monthly

        let start = min(settings.employmentMonth, month)
        let history = settings.history
        let usedHistory = settings.useHistory && history.year == year
            && history.month >= start && history.month < month
        let anchor = usedHistory ? history.month : start - 1
        let anchorIncome = usedHistory ? history.taxableIncome : 0
        let anchorDeductions = usedHistory ? history.deductions : 0
        let anchorPension = usedHistory ? history.personalPension : 0
        let anchorCredit = usedHistory ? history.taxCredit : 0
        let anchorWithheld = usedHistory ? history.withheld : 0
        let cumulative = { (through: Int, annual: Bool) in
            let modeled = max(0, through - anchor)
            let employed = max(0, through - start + 1)
            let allowance = annual || (settings.upfrontAnnualAllowance && employed > 0)
                ? 60_000 : Double(employed) * 5_000
            let pension = min(12_000, anchorPension + Double(modeled) * deductions.personalPension)
            let total = anchorIncome + Double(modeled) * (taxableIncome - monthlyDeduction)
                - anchorDeductions - pension - allowance - (annual ? deductions.seriousIllnessAnnual : 0)
            let credit = anchorCredit + Double(modeled) * deductions.taxCredit
            return (taxable: max(0, total), tax: money(max(0, tax(on: total) - credit)))
        }
        let current = cumulative(month, false)
        let priorWithheld = month - 1 == anchor ? anchorWithheld
            : max(anchorWithheld, cumulative(month - 1, false).tax)
        let monthlyTax = gross > 0 ? money(max(0, current.tax - priorWithheld)) : 0

        return PayrollResult(payments: payments, personalTotal: personalTotal, taxableSoFar: current.taxable,
                             monthlyTax: monthlyTax, takeHome: money(max(0, gross - personalTotal - monthlyTax)),
                             projectedAnnualTax: cumulative(12, true).tax, usedHistory: usedHistory)
    }

    private static func money(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}
