import Foundation

// Standalone runner so the suite works with Command Line Tools (no Xcode/XCTest required).
private func XCTAssertTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
    precondition(value, "Expected true", file: (file), line: line)
}
private func XCTAssertFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
    precondition(!value, "Expected false", file: (file), line: line)
}
private func XCTAssertNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    precondition(value == nil, "Expected nil", file: (file), line: line)
}
private func XCTAssertNotNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    precondition(value != nil, "Expected non-nil", file: (file), line: line)
}
private func XCTAssertEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #filePath, line: UInt = #line) {
    precondition(lhs == rhs, "Expected \(rhs), got \(lhs)", file: (file), line: line)
}

@main
struct CodexTests {
    static func main() async throws {
        let fixture = #"{"command":{"data":{"groups":[{"buckets":[{"id":"3p-weekly","remaining_fraction":0},{"id":"gemini-weekly","remaining_fraction":0.75},{"id":"gemini-5h","remaining_fraction":0.002,"reset_time":"2026-12-16T03:57:33Z"}]}]}}}"#
        let google = googleReading(Data(fixture.utf8))
        XCTAssertEqual(google.windows.map(\.percent), [99.8, 25])
        XCTAssertEqual(google.binding?.blocked, false)
        XCTAssertNotNil(google.binding?.resetsAt)
        XCTAssertFalse(googleReading(Data("{}".utf8)).hasData)
        if CommandLine.arguments.contains("--google") {
            let live = await readGoogle()
            XCTAssertTrue(live.hasData)
            print("Gemini used:", live.windows.map(\.percent))
        }
        // Every provider logo parses into a shape that fills its 24-point grid.
        for (key, shape) in ProviderIcon.shapes {
            let box = shape.boundingBoxOfPath
            precondition(!shape.isEmpty && box.minX >= -0.5 && box.minY >= -0.5 && box.maxX <= 24.5 && box.maxY <= 24.5
                && box.width > 12 && box.height > 12, "Logo \(key) parsed to \(box)")
        }
        XCTAssertEqual(Set(ProviderIcon.shapes.keys), ["CC", "GPT", "GEM", "OC", "DS", "DI"])
        // A failed fetch or no data shows as unknown, never as a percentage.
        var stale = codexReading(CodexTests().response())
        XCTAssertFalse(stale.unknown)
        stale.stale = true
        XCTAssertTrue(stale.unknown)
        XCTAssertTrue(Reading(name: "Claude", short: "CC", error: "HTTP 429").unknown)
        let tests = CodexTests()
        tests.testServerUsageIsNotZeroedWhenResetTimestampIsPast()
        tests.testFullWeeklyWindowWins()
        tests.testServerBlockIsRespectedBeforeRoundedUsageReaches100()
        tests.testActualZeroIsAccepted()
        tests.testMissingOrInvalidUsageIsUnknownNotZero()
        try await tests.testLiveRequestAndFailures()
        if CommandLine.arguments.contains("--live") {
            let live = await readCodex()
            if let error = live.error {
                FileHandle.standardError.write(Data("Live Codex check failed: \(error)\n".utf8))
                exit(1)
            }
            print("Live Codex: " + live.windows.map { "\($0.label): \($0.percent)%" }.joined(separator: ", "))
        }
        print("Passed all 6 Codex regression tests")
    }
    private func response(primary: Double = 19, weekly: Double = 3,
                          reset: Double = 1, limited: Bool = false) -> [String: Any] {
        ["rate_limit": [
            "allowed": !limited, "limit_reached": limited,
            "primary_window": ["used_percent": primary, "reset_at": reset],
            "secondary_window": ["used_percent": weekly, "reset_at": reset + 604800]
        ]]
    }

    func testServerUsageIsNotZeroedWhenResetTimestampIsPast() {
        let reading = codexReading(response())
        XCTAssertNil(reading.error)
        XCTAssertEqual(reading.windows.map(\.percent), [19, 3])
        XCTAssertEqual(reading.binding?.percent, 19)
        XCTAssertEqual(reading.windows.first?.resetsAt, Date(timeIntervalSince1970: 1))
    }

    func testFullWeeklyWindowWins() {
        let reading = codexReading(response(weekly: 100, limited: true))
        XCTAssertEqual(reading.binding?.label, "Weekly")
        XCTAssertEqual(reading.binding?.percent, 100)
        XCTAssertEqual(reading.binding?.blocked, true)
    }

    func testServerBlockIsRespectedBeforeRoundedUsageReaches100() {
        let reading = codexReading(response(primary: 99.5, limited: true))
        XCTAssertEqual(reading.binding?.blocked, true)
    }

    func testActualZeroIsAccepted() {
        let reading = codexReading(response(primary: 0, weekly: 0))
        XCTAssertNil(reading.error)
        XCTAssertEqual(reading.binding?.percent, 0)
        XCTAssertEqual(reading.binding?.blocked, false)
    }

    func testMissingOrInvalidUsageIsUnknownNotZero() {
        for json: [String: Any] in [[:], ["rate_limit": [:]],
                                    ["rate_limit": ["primary_window": ["used_percent": "unknown"]]]] {
            let reading = codexReading(json)
            XCTAssertNotNil(reading.error)
            XCTAssertFalse(reading.hasData)
            XCTAssertNil(reading.binding)
        }
    }

    func testLiveRequestAndFailures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let auth = directory.appendingPathComponent("auth.json")
        try JSONSerialization.data(withJSONObject: ["tokens": [
            "access_token": "test-token", "account_id": "test-account"
        ]]).write(to: auth)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodexProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        CodexProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://chatgpt.com/backend-api/wham/usage")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "test-account")
            return (200, try JSONSerialization.data(withJSONObject: self.response()))
        }
        let live = await readCodex(authURL: auth, session: session)
        XCTAssertEqual(live.binding?.percent, 19)
        XCTAssertNil(live.error)

        for status in [401, 403, 429, 500] {
            CodexProtocol.handler = { _ in (status, Data()) }
            let failed = await readCodex(authURL: auth, session: session)
            XCTAssertNotNil(failed.error)
            XCTAssertFalse(failed.hasData)
            if status == 401 { XCTAssertTrue(failed.error?.contains("HTTP 401") == true) }
        }

        CodexProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await readCodex(authURL: auth, session: session)
        XCTAssertNotNil(offline.error)
        XCTAssertNil(offline.binding)

        try Data("{}".utf8).write(to: auth)
        let missingLogin = await readCodex(authURL: auth, session: session)
        XCTAssertTrue(missingLogin.error?.contains("auth.json") == true)
        XCTAssertNil(missingLogin.binding)
    }
}

private final class CodexProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
