import Foundation

enum WorkExpenseCategory: String, Codable, CaseIterable, Identifiable {
    case commute, meal, coffee, office, other

    var id: Self { self }

    var title: String {
        switch self {
        case .commute: return "通勤"
        case .meal: return "餐饮"
        case .coffee: return "咖啡"
        case .office: return "办公"
        case .other: return "其他"
        }
    }

    var symbol: String {
        switch self {
        case .commute: return "tram.fill"
        case .meal: return "fork.knife"
        case .coffee: return "cup.and.saucer.fill"
        case .office: return "briefcase.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }
}

struct WorkExpense: Codable, Identifiable, Equatable {
    static let noteLimit = 60

    let id: UUID
    let date: Date
    let day: Date
    let amount: Double
    let category: WorkExpenseCategory
    let note: String

    var displayTitle: String {
        note.isEmpty ? category.title : note
    }
}

enum WorkExpenseIssue: Error, Equatable, Identifiable {
    case unavailable, privacyLocked, invalidAmount, noteTooLong, notFound

    var id: Self { self }

    var message: String {
        switch self {
        case .unavailable: return "无法读取或保存本机支出记录。请重启应用后重试。"
        case .privacyLocked: return "请先关闭隐私模式，再修改支出记录。"
        case .invalidAmount: return "请输入大于 0 的有效金额。"
        case .noteTooLong: return "支出详情最多 \(WorkExpense.noteLimit) 个字符。"
        case .notFound: return "这笔支出记录已不存在。"
        }
    }
}

struct WorkExpenseLedger: Codable, Equatable {
    var entries: [WorkExpense] = []

    func entries(on day: Date, calendar: Calendar) -> [WorkExpense] {
        entries.filter { calendar.isDate($0.day, inSameDayAs: day) }
            .sorted { $0.date > $1.date }
    }

    func entries(in period: DateInterval) -> [WorkExpense] {
        entries.filter { $0.day >= period.start && $0.day < period.end }
            .sorted { $0.date > $1.date }
    }

    func total(on day: Date, calendar: Calendar) -> Double {
        Self.rounded(entries(on: day, calendar: calendar).reduce(0) { $0 + $1.amount })
    }

    func total(in period: DateInterval) -> Double {
        Self.rounded(entries(in: period).reduce(0) { $0 + $1.amount })
    }

    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
