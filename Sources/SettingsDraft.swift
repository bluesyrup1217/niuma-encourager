import Foundation

struct SettingsDraft: Equatable {
    var values: AppSettings
    var salary: String
    var start: String
    var end: String
    var lunchStart: String
    var lunchEnd: String
    var celebrationStep: String
    var encouragementMinutes: String
    var emoji: String
    var lunchEmoji: String
    var offWorkEmoji: String
    var payroll: PayrollDraft
    var incomeBasis: IncomeBasis?

    init(_ settings: AppSettings) {
        values = settings
        salary = Self.amountText(settings.monthlySalary)
        start = Fmt.clock(settings.startMinutes)
        end = Fmt.clock(settings.endMinutes)
        lunchStart = Fmt.clock(settings.lunchStart)
        lunchEnd = Fmt.clock(settings.lunchEnd)
        celebrationStep = Self.amountText(settings.incomeCelebrationStep)
        encouragementMinutes = String(settings.encouragementMinutes)
        emoji = settings.menuBarEmoji
        lunchEmoji = settings.menuBarLunchEmoji
        offWorkEmoji = settings.menuBarOffWorkEmoji
        payroll = PayrollDraft(values: settings.payroll)
    }

    func resolved() -> Result<AppSettings, AppSettings.Issue> {
        var settings = values
        guard let salary = Self.amount(salary), salary >= 0 else { return .failure(.salary) }
        guard let start = Self.minutes(start), let end = Self.minutes(end), start < end else {
            return .failure(.schedule)
        }
        settings.monthlySalary = salary
        settings.startMinutes = start
        settings.endMinutes = end
        let lunchFrom = Self.minutes(lunchStart)
        let lunchTo = Self.minutes(lunchEnd)
        if settings.lunchEnabled && (lunchFrom == nil || lunchTo == nil) { return .failure(.lunch) }
        settings.lunchStart = lunchFrom ?? settings.lunchStart
        settings.lunchEnd = lunchTo ?? settings.lunchEnd
        if let step = Self.amount(celebrationStep), AppSettings.validIncomeCelebrationStep(step) {
            settings.incomeCelebrationStep = step
        } else if settings.incomeCelebrationEnabled {
            return .failure(.celebration)
        }
        if let minutes = validEncouragementMinutes {
            settings.encouragementMinutes = minutes
        } else if settings.workEncouragementEnabled {
            return .failure(.encouragement)
        }
        guard AppSettings.normalizedEmoji(emoji) != nil,
              AppSettings.normalizedEmoji(lunchEmoji) != nil,
              AppSettings.normalizedEmoji(offWorkEmoji) != nil else { return .failure(.emoji) }
        let appearance = menuBarAppearance
        settings.menuBarEmoji = appearance.menuBarEmoji
        settings.menuBarLunchEmoji = appearance.menuBarLunchEmoji
        settings.menuBarOffWorkEmoji = appearance.menuBarOffWorkEmoji
        guard let payroll = payroll.resolved() else { return .failure(.payroll) }
        settings.payroll = payroll
        if let issue = settings.issue { return .failure(issue) }
        return .success(settings)
    }

    var menuBarAppearance: AppSettings {
        var appearance = values
        appearance.menuBarEmoji = AppSettings.normalizedEmoji(emoji) ?? values.menuBarEmoji
        appearance.menuBarLunchEmoji = AppSettings.normalizedEmoji(lunchEmoji) ?? values.menuBarLunchEmoji
        appearance.menuBarOffWorkEmoji = AppSettings.normalizedEmoji(offWorkEmoji) ?? values.menuBarOffWorkEmoji
        return appearance
    }

    var validEncouragementMinutes: Int? {
        guard let minutes = Int(Self.normalized(encouragementMinutes)),
              AppSettings.encouragementMinuteRange.contains(minutes) else { return nil }
        return minutes
    }

    static func amountText(_ value: Double) -> String {
        let text = String(value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    static func amount(_ raw: String) -> Double? {
        let text = normalized(raw)
        if text.contains(",") {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            let groups = parts.first?.split(separator: ",", omittingEmptySubsequences: false) ?? []
            guard parts.count <= 2, let first = groups.first, (1...3).contains(first.count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  groups.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                  parts.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        }
        guard let value = Double(text.replacingOccurrences(of: ",", with: "")), value.isFinite else { return nil }
        return value
    }

    private static func minutes(_ raw: String) -> Int? {
        let parts = normalized(raw).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    private static func normalized(_ text: String) -> String {
        (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct PayrollDraft: Equatable {
    var values: PayrollSettings
    private var amounts: [WritableKeyPath<PayrollSettings, Double>: String] = [:]
    private var optionalAmounts: [WritableKeyPath<PayrollSettings, Double?>: String] = [:]

    subscript(amount path: WritableKeyPath<PayrollSettings, Double>) -> String {
        get { amounts[path] ?? SettingsDraft.amountText(values[keyPath: path]) }
        set {
            amounts[path] = newValue == SettingsDraft.amountText(values[keyPath: path]) ? nil : newValue
        }
    }

    subscript(optionalAmount path: WritableKeyPath<PayrollSettings, Double?>) -> String {
        get { optionalAmounts[path] ?? values[keyPath: path].map(SettingsDraft.amountText) ?? "" }
        set {
            let saved = values[keyPath: path].map(SettingsDraft.amountText) ?? ""
            optionalAmounts[path] = newValue == saved ? nil : newValue
        }
    }

    mutating func selectCity(_ city: PayrollCity) {
        if let edited = resolved() { values = edited }
        values.selectCity(city)
        if city != .custom {
            for kind in Contribution.allCases {
                amounts.removeValue(forKey: \PayrollSettings.[kind].employeePercent)
                amounts.removeValue(forKey: \PayrollSettings.[kind].employeeFixed)
                optionalAmounts.removeValue(forKey: \PayrollSettings.[kind].base)
                optionalAmounts.removeValue(forKey: \PayrollSettings.[kind].minimum)
                optionalAmounts.removeValue(forKey: \PayrollSettings.[kind].maximum)
                optionalAmounts.removeValue(forKey: \PayrollSettings.[kind].employerPercent)
            }
            optionalAmounts.removeValue(forKey: \PayrollSettings.housingTaxBaseLimit)
        }
    }

    func resolved() -> PayrollSettings? {
        guard values.enabled else { return values }
        var result = values
        for (path, text) in amounts {
            guard let amount = SettingsDraft.amount(text), Payroll.validAmount(amount) else { return nil }
            result[keyPath: path] = amount
        }
        for (path, text) in optionalAmounts {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result[keyPath: path] = nil
            } else {
                guard let amount = SettingsDraft.amount(text), Payroll.validAmount(amount) else { return nil }
                result[keyPath: path] = amount
            }
        }
        return result.isValid ? result : nil
    }
}
