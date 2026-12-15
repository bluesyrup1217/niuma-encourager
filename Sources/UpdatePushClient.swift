import Foundation

struct UpdateVersion: Comparable, Hashable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if part.count > 1, part.first == "0" { return nil }
            guard let number = Int(part) else { return nil }
            values.append(number)
        }
        major = values[0]
        minor = values[1]
        patch = values[2]
    }

    static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

struct UpdatePushMessage: Equatable {
    enum Kind: String, Equatable {
        case latest
        case update
    }

    let kind: Kind
    let architecture: String
    let channel: String
    let version: String
    let displayVersion: String
}

enum UpdatePushEndpoint {
    static func eventsURL(fromFeedURL feedURL: URL) -> URL? {
        guard feedURL.scheme == "https",
              feedURL.lastPathComponent == "appcast.xml" else { return nil }
        return feedURL.deletingLastPathComponent().appendingPathComponent("events")
    }
}

enum UpdatePushDecision {
    static func shouldTriggerCheck(currentVersion: UpdateVersion?,
                                   dismissedVersion: String?,
                                   activePromptVersion: String?,
                                   message: UpdatePushMessage) -> Bool {
        guard let currentVersion,
              let incoming = UpdateVersion(message.version),
              incoming > currentVersion else { return false }
        if dismissedVersion == message.version { return false }
        if let active = activePromptVersion.flatMap(UpdateVersion.init), active >= incoming { return false }
        return true
    }
}

struct SSEByteParser {
    private struct Payload: Decodable {
        let architecture: String
        let channel: String
        let version: String
        let displayVersion: String

        enum CodingKeys: String, CodingKey {
            case architecture, channel, version
            case displayVersion = "display_version"
        }
    }

    private static let maxLineBytes = 16 * 1024

    private var lineBuffer: [UInt8] = []
    private var lineOverflowed = false
    private var eventName: String?
    private var dataLines: [String] = []
    private(set) var retrySeconds: TimeInterval?

    mutating func feed(_ byte: UInt8) -> UpdatePushMessage? {
        if byte == 0x0A { // '\n'
            if lineOverflowed {
                lineBuffer.removeAll(keepingCapacity: true)
                lineOverflowed = false
                resetEvent()
                return nil
            }
            if lineBuffer.last == 0x0D { // '\r'
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            return processLine(line)
        }
        if !lineOverflowed {
            if lineBuffer.count < Self.maxLineBytes {
                lineBuffer.append(byte)
            } else {
                lineOverflowed = true
            }
        }
        return nil
    }

    mutating func feed<S: Sequence>(_ bytes: S) -> [UpdatePushMessage] where S.Element == UInt8 {
        var messages: [UpdatePushMessage] = []
        for byte in bytes {
            if let message = feed(byte) {
                messages.append(message)
            }
        }
        return messages
    }

    private mutating func processLine(_ line: String) -> UpdatePushMessage? {
        if line.isEmpty {
            defer { resetEvent() }
            guard let name = eventName,
                  let kind = UpdatePushMessage.Kind(rawValue: name),
                  !dataLines.isEmpty else { return nil }
            let raw = dataLines.joined(separator: "\n")
            guard let data = raw.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  UpdateVersion(payload.version) != nil else { return nil }
            return UpdatePushMessage(
                kind: kind,
                architecture: payload.architecture,
                channel: payload.channel,
                version: payload.version,
                displayVersion: payload.displayVersion
            )
        }
        if line.first == ":" { return nil }
        let field: Substring
        let value: String
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var rest = line[line.index(after: colon)...]
            if rest.first == " " { rest = rest.dropFirst() }
            value = String(rest)
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event":
            eventName = value
        case "data":
            dataLines.append(value)
        case "retry":
            if let ms = Int(value), ms >= 1000 {
                retrySeconds = min(TimeInterval(ms) / 1000.0, 60.0)
            }
        default:
            break
        }
        return nil
    }

    private mutating func resetEvent() {
        eventName = nil
        dataLines.removeAll(keepingCapacity: true)
    }
}

@MainActor
final class UpdatePushClient {
    private let url: URL
    private let session: URLSession
    private let onMessage: (UpdatePushMessage) -> Void
    private var task: Task<Void, Never>?
    private var isRunning = false

    init(url: URL, session: URLSession? = nil, onMessage: @escaping (UpdatePushMessage) -> Void) {
        self.url = url
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 75
            config.timeoutIntervalForResource = 24 * 60 * 60
            config.waitsForConnectivity = true
            self.session = URLSession(configuration: config)
        }
        self.onMessage = onMessage
    }

    deinit {
        task?.cancel()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        launchLoop()
    }

    func stop() {
        isRunning = false
        task?.cancel()
        task = nil
    }

    func reconnectNow() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        launchLoop()
    }

    private func launchLoop() {
        let url = self.url
        let session = self.session
        task = Task { [weak self] in
            var backoff: TimeInterval = 3
            while !Task.isCancelled {
                var nextDelay = backoff
                do {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                    request.httpMethod = "GET"
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }
                    guard http.statusCode == 200 else {
                        if let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init),
                           retry.isFinite, retry > 0 {
                            nextDelay = min(max(retry, 5), 300)
                        }
                        throw URLError(.badServerResponse)
                    }
                    let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                    guard contentType.contains("text/event-stream") else {
                        throw URLError(.cannotDecodeContentData)
                    }

                    backoff = 3
                    var parser = SSEByteParser()
                    for try await byte in bytes {
                        if Task.isCancelled { return }
                        if let message = parser.feed(byte) {
                            await MainActor.run { [weak self] in
                                guard let self, self.isRunning else { return }
                                self.onMessage(message)
                            }
                        }
                    }
                    nextDelay = parser.retrySeconds ?? 5
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    backoff = min(backoff * 2, 60)
                }

                let jitter = Double.random(in: 0...1.5)
                let sleepSeconds = max(1, nextDelay + jitter)
                try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
            }
        }
    }
}
