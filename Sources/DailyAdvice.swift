import Combine
import Foundation

struct DailyAdviceInput: Encodable {
    struct Activity: Encodable {
        let daysWorked: Int
        let workMinutes: Int
        let overtimeMinutes: Int
        let breakMinutes: Int

        init(shifts: [PunchShift], through date: Date) {
            let totals = PunchLedger.totals(shifts, through: date)
            daysWorked = Set(shifts.map(\.day)).count
            workMinutes = Int(totals.workedSeconds / 60)
            overtimeMinutes = min(workMinutes, Int(totals.extraSeconds / 60))
            breakMinutes = min(workMinutes, Int(totals.moyuSeconds / 60))
        }
    }

    let yesterday: Activity
    let currentPeriod: Activity
    let todayIsWorkday: Bool

    init(store: AppStore, at date: Date) {
        let ledger = store.punchLedger
        let calendar = ledger.calendar
        let today = calendar.startOfDay(for: date)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: today)!
        let period = store.payCycle(containing: date)
        let settled = ledger.shifts.reversed()
            .prefix { $0.day >= min(period.start, yesterdayStart) }
            .filter { $0.end.map { $0 <= date } ?? false }
            .reversed()
        yesterday = Activity(shifts: settled.filter { $0.day == yesterdayStart }, through: date)
        currentPeriod = Activity(shifts: settled.filter { $0.day >= period.start && $0.day < period.end }, through: date)
        todayIsWorkday = ledger.annualLeave(on: today) == nil && store.isWorkday(date, calendar: calendar)
    }
}

enum DailyAdviceAPI {
    private struct Payload: Encodable {
        let feature = "daily_work_advice"
        let input: DailyAdviceInput
    }

    private struct Response: Decodable {
        let feature: String
        let text: String
    }

    struct Rejected: Error {
        let retryAfter: TimeInterval
    }

    private static let endpoint = URL(string: "https://111.228.10.63/niuma-ai/v1/run")!
    private static let session = URLSession(configuration: .ephemeral)

    static func accessToken() -> String? {
        let url = URL.applicationSupportDirectory
            .appendingPathComponent("com.niuma.encourager/ai-access-token")
        guard let value = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.count == 64 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            ? token : nil
    }

    static func generate(_ input: DailyAdviceInput, token: String) async throws -> String {
        let payload = Payload(input: input)
        var request = URLRequest(url: endpoint, timeoutInterval: 50)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
            throw Rejected(retryAfter: retry.isFinite ? retry : 0)
        }
        let result = try JSONDecoder().decode(Response.self, from: data)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.feature == payload.feature, !text.isEmpty else { throw URLError(.cannotParseResponse) }
        return text
    }
}

@MainActor
final class DailyAdvice: ObservableObject {
    enum State: Equatable {
        case disabled, hidden, waiting, missingCredential, loading, unavailable
        case ready(String)
        case refreshFailed(previous: String, message: String)
    }

    private struct Cache: Codable {
        let day: String
        let text: String
    }

    private static let enabledKey = "dailyAdviceEnabled"
    private static let cacheKey = "dailyAdviceCacheV1"

    @Published private(set) var state: State = .disabled
    private(set) var isEnabled: Bool
    private let defaults: UserDefaults
    private let token: () -> String?
    private let generate: (DailyAdviceInput, String) async throws -> String
    private var cache: Cache?
    private var day: String?
    private var task: Task<Void, Never>?
    private var retryAt: Date?
    private var serverRetryAt: Date?

    init(defaults: UserDefaults = .standard, token: @escaping () -> String? = DailyAdviceAPI.accessToken,
         generate: @escaping (DailyAdviceInput, String) async throws -> String = DailyAdviceAPI.generate) {
        self.defaults = defaults
        self.token = token
        self.generate = generate
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        cache = defaults.data(forKey: Self.cacheKey).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
    }

    func setEnabled(_ enabled: Bool, store: AppStore, at date: Date = Date()) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        retryAt = nil
        update(store: store, at: date)
    }

    func reset() {
        cancel()
        isEnabled = false
        cache = nil
        retryAt = nil
        serverRetryAt = nil
        defaults.removeObject(forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.cacheKey)
        show(.disabled)
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func update(store: AppStore, at date: Date) {
        request(store: store, at: date, manually: false)
    }

    func refresh(store: AppStore, at date: Date = Date()) {
        request(store: store, at: date, manually: true)
    }

    private func request(store: AppStore, at date: Date, manually: Bool) {
        let today = AppStore.dayKey(date)
        if day != today {
            cancel()
            day = today
            retryAt = nil
            if let cache, cache.day != today {
                self.cache = nil
                defaults.removeObject(forKey: Self.cacheKey)
            }
        }

        if store.privacyMode || !isEnabled {
            cancel()
            show(store.privacyMode ? .hidden : .disabled)
            return
        }
        guard task == nil else { return }
        if !manually, let cache {
            if case .refreshFailed = state { return }
            show(.ready(cache.text))
            return
        }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        guard store.isConfigured, store.isScheduleValid, !store.punchLedgerUnavailable,
              manually || minutes >= store.startMinutes else {
            show(.waiting)
            return
        }
        if let serverRetryAt, date < serverRetryAt {
            showFailure("AI 服务暂时无法接收新请求，请稍后再试。")
            return
        }
        if !manually, let retryAt, date < retryAt {
            if state != .missingCredential { show(.unavailable) }
            return
        }
        guard let token = token() else {
            retryAt = date.addingTimeInterval(60)
            if cache != nil { showFailure("这台 Mac 尚未配置 AI 内测凭证。") }
            else { show(.missingCredential) }
            return
        }

        let input = DailyAdviceInput(store: store, at: date)
        let startedAt = Date()
        show(.loading)
        task = Task { [weak self, generate] in
            do {
                let text = try await generate(input, token)
                guard !Task.isCancelled, let self else { return }
                task = nil
                retryAt = nil
                serverRetryAt = nil
                let result = Cache(day: today, text: text)
                cache = result
                if let encoded = try? JSONEncoder().encode(result) {
                    defaults.set(encoded, forKey: Self.cacheKey)
                }
                show(.ready(text))
            } catch {
                guard !Task.isCancelled, let self else { return }
                task = nil
                let retryAfter = (error as? DailyAdviceAPI.Rejected)?.retryAfter ?? 0
                let finishedAt = date.addingTimeInterval(max(0, Date().timeIntervalSince(startedAt)))
                retryAt = finishedAt.addingTimeInterval(max(15 * 60, retryAfter))
                serverRetryAt = retryAfter > 0 ? finishedAt.addingTimeInterval(retryAfter) : nil
                showFailure("刷新失败，已保留上一次建议。")
            }
        }
    }

    private func showFailure(_ message: String) {
        if let cache { show(.refreshFailed(previous: cache.text, message: message)) }
        else { show(.unavailable) }
    }

    private func show(_ value: State) {
        if state != value { state = value }
    }
}
