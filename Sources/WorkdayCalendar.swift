import Foundation

/// 节假日数据按国务院通知年份归档，日期可能跨越年界。
struct WorkdayYear: Codable {
    struct Day: Codable {
        let date: String
        let isOffDay: Bool
    }

    let year: Int
    let papers: [String]
    let days: [Day]

    /// 空文件表示该年份的安排尚未能从数据源取得。
    var isPublished: Bool { !papers.isEmpty && !days.isEmpty }

    func isValid(for expectedYear: Int) -> Bool {
        guard year == expectedYear, isPublished else { return false }
        var seen = Set<String>()
        let calendar = Calendar(identifier: .gregorian)
        for day in days {
            let parts = day.date.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                  let year = Int(parts[0]), let month = Int(parts[1]), let date = Int(parts[2]),
                  (expectedYear - 1...expectedYear + 1).contains(year),
                  (1...12).contains(month), (1...31).contains(date),
                  seen.insert(day.date).inserted else { return false }
            let components = DateComponents(year: year, month: month, day: date)
            guard let value = calendar.date(from: components) else { return false }
            let actual = calendar.dateComponents([.year, .month, .day], from: value)
            guard actual.year == year, actual.month == month, actual.day == date else { return false }
        }
        return true
    }
}

enum WorkdayYearResult {
    case available(WorkdayYear)
    case unavailable
    case failed
}

/// 只请求公开的年度日历文件，不发送薪资或个人设置。
enum WorkdayCalendarClient {
    static func fetchYear(_ year: Int) async -> WorkdayYearResult {
        let sources = [
            "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master/\(year).json",
            "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json"
        ]
        var sawUnpublished = false
        for source in sources {
            guard !Task.isCancelled, let url = URL(string: source) else { break }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      data.count <= 1_000_000,
                      let yearData = try? JSONDecoder().decode(WorkdayYear.self, from: data),
                      yearData.year == year else { continue }
                if !yearData.isPublished {
                    sawUnpublished = true
                    continue
                }
                if yearData.isValid(for: year) { return .available(yearData) }
            } catch {
                if Task.isCancelled { break }
            }
        }
        return sawUnpublished ? .unavailable : .failed
    }
}
