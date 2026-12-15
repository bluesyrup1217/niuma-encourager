import Foundation

@main
struct UpdatePushTests {
    @MainActor
    static func main() async {
        testVersionParsingAndOrdering()
        testEndpointDerivation()
        testSSEByteParser()
        testPushDecision()
        if let rawURL = ProcessInfo.processInfo.environment["NIUMA_TEST_SSE_URL"],
           let url = URL(string: rawURL),
           let notifyURLString = ProcessInfo.processInfo.environment["NIUMA_TEST_NOTIFY_URL"],
           let notifyURL = URL(string: notifyURLString),
           let secret = ProcessInfo.processInfo.environment["NIUMA_TEST_NOTIFY_SECRET"],
           let appcastPath = ProcessInfo.processInfo.environment["NIUMA_TEST_APPCAST_PATH"] {
            await testLiveSSEClient(eventsURL: url, notifyURL: notifyURL, secret: secret, appcastPath: appcastPath)
        }
        print("更新推送版本解析、SSE 协议、实时长连接与触发决策测试通过")
    }

    private static func testVersionParsingAndOrdering() {
        precondition(UpdateVersion("3.3.7")! < UpdateVersion("3.3.8")!)
        precondition(UpdateVersion("3.3.9")! < UpdateVersion("3.3.10")!)
        precondition(UpdateVersion("3.9.9")! < UpdateVersion("3.10.0")!)
        precondition(UpdateVersion("3.10.0")! < UpdateVersion("4.0.0")!)
        precondition(UpdateVersion("0.0.0")! == UpdateVersion("0.0.0")!)
        precondition(UpdateVersion("3.3.07") == nil)
        precondition(UpdateVersion("3.3") == nil)
        precondition(UpdateVersion("3.3.7beta1") == nil)
        precondition(UpdateVersion("") == nil)
    }

    private static func testEndpointDerivation() {
        let preview = URL(string: "https://111.228.10.63/niuma-updates/macos/arm64/preview/appcast.xml")!
        precondition(
            UpdatePushEndpoint.eventsURL(fromFeedURL: preview)?.absoluteString
                == "https://111.228.10.63/niuma-updates/macos/arm64/preview/events"
        )
        let stable = URL(string: "https://111.228.10.63/niuma-updates/macos/universal/stable/appcast.xml")!
        precondition(
            UpdatePushEndpoint.eventsURL(fromFeedURL: stable)?.absoluteString
                == "https://111.228.10.63/niuma-updates/macos/universal/stable/events"
        )
        let insecure = URL(string: "http://111.228.10.63/niuma-updates/macos/arm64/preview/appcast.xml")!
        precondition(UpdatePushEndpoint.eventsURL(fromFeedURL: insecure) == nil)
        let wrongFile = URL(string: "https://111.228.10.63/niuma-updates/macos/arm64/preview/other.xml")!
        precondition(UpdatePushEndpoint.eventsURL(fromFeedURL: wrongFile) == nil)
    }

    private static func testSSEByteParser() {
        var parser = SSEByteParser()
        let stream = """
        retry: 15000

        : keepalive

        id: 3.3.7
        event: latest
        data: {"architecture":"arm64","channel":"preview","version":"3.3.7","display_version":"3.3.7"}

        event: update\r
        data: {"architecture":"arm64","channel":"preview",\r
        data: "version":"3.3.8","display_version":"3.3.8beta1"}\r
        \r
        event: unknown
        data: {"architecture":"arm64","channel":"preview","version":"3.3.9","display_version":"3.3.9"}

        event: update
        data: {"architecture":"arm64","channel":"preview","version":"bad","display_version":"bad"}

        """

        // Feed in small fragmented chunks to verify boundary safety.
        let bytes = Array(stream.utf8)
        var parsed: [UpdatePushMessage] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 7, bytes.count)
            parsed.append(contentsOf: parser.feed(bytes[offset..<end]))
            offset = end
        }

        precondition(parser.retrySeconds == 15.0)
        precondition(parsed.count == 2)
        precondition(parsed[0] == UpdatePushMessage(
            kind: .latest,
            architecture: "arm64",
            channel: "preview",
            version: "3.3.7",
            displayVersion: "3.3.7"
        ))
        precondition(parsed[1] == UpdatePushMessage(
            kind: .update,
            architecture: "arm64",
            channel: "preview",
            version: "3.3.8",
            displayVersion: "3.3.8beta1"
        ))
    }

    private static func testPushDecision() {
        let current = UpdateVersion("3.3.7")!
        let same = UpdatePushMessage(kind: .latest, architecture: "arm64", channel: "preview",
                                     version: "3.3.7", displayVersion: "3.3.7")
        let newer = UpdatePushMessage(kind: .update, architecture: "arm64", channel: "preview",
                                      version: "3.3.8", displayVersion: "3.3.8")
        let evenNewer = UpdatePushMessage(kind: .update, architecture: "arm64", channel: "preview",
                                          version: "3.3.9", displayVersion: "3.3.9")

        precondition(!UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: nil, activePromptVersion: nil, message: same
        ))
        precondition(UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: nil, activePromptVersion: nil, message: newer
        ))
        precondition(!UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: "3.3.8", activePromptVersion: nil, message: newer
        ))
        precondition(UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: "3.3.8", activePromptVersion: nil, message: evenNewer
        ))
        precondition(!UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: nil, activePromptVersion: "3.3.8", message: newer
        ))
        precondition(UpdatePushDecision.shouldTriggerCheck(
            currentVersion: current, dismissedVersion: nil, activePromptVersion: "3.3.8", message: evenNewer
        ))
    }

    @MainActor
    private static func testLiveSSEClient(eventsURL: URL, notifyURL: URL, secret: String, appcastPath: String) async {
        var received: [UpdatePushMessage] = []
        let client = UpdatePushClient(url: eventsURL) { message in
            received.append(message)
        }
        client.start()
        defer { client.stop() }

        for _ in 0..<100 where received.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
        precondition(received.count == 1)
        precondition(received[0].kind == .latest && received[0].version == "3.3.7")

        let nextAppcast = """
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
          <channel>
            <title>牛马鼓励器</title>
            <item>
              <title>3.3.8</title>
              <sparkle:version>3.3.8</sparkle:version>
              <sparkle:shortVersionString>3.3.8</sparkle:shortVersionString>
              <enclosure url="https://111.228.10.63/niuma-updates/macos/arm64/preview/NiumaEncourager-3.3.8-arm64.dmg" length="1234" type="application/octet-stream" sparkle:edSignature="abc==" />
            </item>
          </channel>
        </rss>
        """
        try! nextAppcast.write(toFile: appcastPath, atomically: true, encoding: .utf8)

        var req = URLRequest(url: notifyURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        req.httpBody = Data(#"{"architecture":"arm64","channel":"preview"}"#.utf8)
        let (_, response) = try! await URLSession.shared.data(for: req)
        precondition((response as? HTTPURLResponse)?.statusCode == 200)

        for _ in 0..<100 where received.count < 2 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        precondition(received.count == 2)
        precondition(received[1].kind == .update && received[1].version == "3.3.8")
    }
}
