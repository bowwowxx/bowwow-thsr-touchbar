import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    var description: String
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String,
                   line: Int = #line) throws {
    if try !condition() { throw TestFailure(description: "line \(line): \(message)") }
}

private func wait(_ message: String, timeout: TimeInterval = 4, until condition: () -> Bool) throws {
    let expiration = Date().addingTimeInterval(timeout)
    while !condition() {
        try check(Date() < expiration, message)
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

private func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
private let today = date("2026-12-01T10:00:00Z")
private let day = "2026-12-01"
private let fixture = try! Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/taoyuan-2026-12-01.json"))
private let routesFixture = try! Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/routes-2026-12-01.json"))

private func replace(_ data: Data = fixture, _ before: String, _ after: String) -> Data {
    Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: before, with: after).utf8)
}

private func reject(_ data: Data) throws {
    do {
        _ = try Timetable(data, now: today)
    } catch is TimetableError {
        return
    }
    throw TestFailure(description: "Invalid JSON accepted")
}

private final class TestClock {
    private let lock = NSLock()
    private var current = today
    func read() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
    func set(_ value: Date) {
        lock.lock()
        current = value
        lock.unlock()
    }
}

private final class MockRequest: SyncRequest {
    private let lock = NSLock()
    private var didCancel = false
    let day: String
    let download: Download
    let completion: (Result<Data, Error>) -> Void

    init(_ day: String, download: Download, _ completion: @escaping (Result<Data, Error>) -> Void) {
        self.day = day
        self.download = download
        self.completion = completion
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didCancel
    }

    func cancel() {
        lock.lock()
        didCancel = true
        lock.unlock()
    }
}

private final class MockHTTP: TimetableHTTP {
    private let lock = NSLock()
    private var recorded: [MockRequest] = []
    let holdRoutes: Bool

    init(holdRoutes: Bool) { self.holdRoutes = holdRoutes }

    var requests: [MockRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func fetch(day: String, download: Download, completion: @escaping (Result<Data, Error>) -> Void) -> SyncRequest {
        let request = MockRequest(day, download: download, completion)
        if download == .routes, !holdRoutes {
            completion(.failure(HTTPError.status(404, nil)))
            return request
        }
        lock.lock()
        recorded.append(request)
        lock.unlock()
        return request
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var code = 200
        var headers: [String: String] = ["Content-Type": "text/plain"]
        var chunks: [Data] = []
        var error: URLError?
    }
    static var reply = Reply()
    private static let lock = NSLock()
    private static var seen: URLRequest?

    static var last: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let routes = request.url?.path.contains("/routes/") == true
        if !routes { Self.seen = request }
        let reply = routes ? Reply(code: 404) : Self.reply
        Self.lock.unlock()
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let result = HTTPURLResponse(url: request.url!, statusCode: reply.code, httpVersion: "HTTP/1.1",
                                     headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: result, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func setReply(_ value: Reply) {
        lock.lock()
        reply = value
        lock.unlock()
    }
}

private final class Harness {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bowwow-store-" + UUID().uuidString)
    let suite = "com.bowwow.thsr.tests." + UUID().uuidString
    let clock = TestClock()
    let mock: MockHTTP
    var state = BoardState(now: today, day: day)
    var store: TimetableStore!
    private var started = false
    private var writeCount = 0
    private let lock = NSLock()

    var directory: URL { root.appendingPathComponent("THSR") }
    var file: URL { directory.appendingPathComponent("timetable.json") }
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    var writes: Int {
        lock.lock()
        defer { lock.unlock() }
        return writeCount
    }

    init(automatic: Bool, seed: Data? = nil, poll: TimeInterval = 10, blockDirectory: Bool = false,
         http: TimetableHTTP? = nil, failWrite: Bool = false, holdRoutes: Bool = false) throws {
        mock = MockHTTP(holdRoutes: holdRoutes)
        defaults.set(automatic, forKey: TimetableStore.automaticSyncKey)
        if blockDirectory {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data().write(to: directory)
        } else if let seed {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try seed.write(to: file)
        }
        setup(poll: poll, http: http, failWrite: failWrite)
    }

    private func setup(poll: TimeInterval, http: TimetableHTTP?, failWrite: Bool) {
        store = TimetableStore(directory: directory, defaults: defaults, clock: clock.read, http: http ?? mock,
            write: { [weak self] data, url in
                guard let self else { return }
                if failWrite { throw CocoaError(.fileWriteNoPermission) }
                try data.write(to: url, options: .atomic)
                self.lock.lock()
                self.writeCount += 1
                self.lock.unlock()
            }, pollInterval: poll, periodic: false, networkCooldown: 0.03, monitorNetwork: false
        ) { [weak self] state in
            precondition(Thread.isMainThread)
            self?.state = state
        }
    }

    func start() {
        started = true
        store.start()
    }

    func restart() {
        store.stop()
        setup(poll: 10, http: nil, failWrite: false)
        store.start()
    }

    deinit {
        if started { store.stop() }
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    func receive(_ count: Int) throws -> MockRequest {
        try wait("await HTTP request \(count)") { self.mock.requests.count >= count }
        return mock.requests[count - 1]
    }

    func bytes() throws -> Data { try Data(contentsOf: file) }

    func importBytes(_ data: Data) throws -> String? {
        let arbitrary = root.appendingPathComponent("任意檔名.json")
        try data.write(to: arbitrary)
        var returned = false
        var error: String?
        store.importFile(arbitrary) {
            error = $0
            returned = true
        }
        try wait("import result") { returned }
        return error
    }
}

@main
enum TimetableTests {
    static func main() {
        if CommandLine.arguments.count == 6, CommandLine.arguments[1] == "--validate-release-files" {
            do {
                let serviceDate = CommandLine.arguments[2]
                guard let start = TaipeiTime.start(of: serviceDate),
                      let station = Station.lookup(CommandLine.arguments[3]) else {
                    throw TestFailure(description: "Invalid service date or station ID")
                }
                let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4]))
                let routeBytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[5]))
                let timetable = try Timetable(bytes, now: start, station: station)
                let routes = try RouteTimetable(routeBytes, now: start)
                let sampleTime = start.addingTimeInterval(18 * 60 * 60)
                print("PASS live-source date \(timetable.day), station \(station.id) (\(bytes.count) bytes), routes \(routes.day) (\(routeBytes.count) bytes); \(routes.positions(at: sampleTime).count) estimated trains at 18:00")
            } catch {
                print("FAIL live-source validation: \(error)")
                Darwin.exit(1)
            }
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--validate-current" {
            do {
                let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
                let now = Date()
                let parsed = try Timetable(bytes, now: now)
                let raw: [Train] = try JSONDecoder().decode([Train].self, from: bytes)
                print("PASS live sample \(parsed.day), north \(raw.filter { $0.direction == .north }.count), south \(raw.filter { $0.direction == .south }.count), \(bytes.count) bytes")
            } catch {
                print("FAIL live sample: \(error)")
                Darwin.exit(1)
            }
            return
        }
        let tests: [(String, () throws -> Void)] = [
            ("T01 offline cold start", offline),
            ("T02 yesterday remains available as a labeled reference", yesterday),
            ("T03 HTTP 200 persists raw bytes", syncSuccess),
            ("T04 HTTP and transport failures", networkErrors),
            ("T05 invalid responses, byte caps and retry dates", invalidResponses),
            ("T06 T07 import, invalid file, same bytes and restart", imports),
            ("T08 T09 watcher, in-place overwrite, deletion and fallback", watcher),
            ("T10 T11 T12 validation, ordering and countdown boundaries", calculations),
            ("T13 T14 midnight, clock notification and Taipei timezone", clockChanges),
            ("T15 T16 retry, network event and sync toggle", events),
            ("T17 serialized sync, import, Finder and stale responses", races),
            ("T18 writes and directory errors", writeFailures),
            ("T22 exit cancels HTTP", exitCancels),
            ("T23 many updates and unchanged bytes", repeated),
            ("T24 station selection, persistence and separate offline caches", stationSelection),
            ("T25 selected station and full routes refresh independently", dailyDownloads),
            ("T26 route order, express stops, dwell, interpolation and midnight", routePositions),
            ("T27 route and station imports are validated and isolated", routesImport),
            ("T28 automatic sync reuses healthy routes and repairs damaged caches", automaticRouteRepair),
            ("T29 railway speed, continuous travel and frame independence", railwaySpeed),
            ("T30 railway stop request and boarding dwell", railwayStop),
            ("T31 railway tunnel reversal and delayed station arrival", railwayTurnaround)
        ]
        var errors = 0
        for (name, test) in tests {
            do {
                try test()
                print("PASS \(name)")
            } catch {
                errors += 1
                print("FAIL \(name): \(error)")
            }
        }
        print("\(tests.count - errors)/\(tests.count) test groups passed")
        if errors > 0 { Darwin.exit(1) }
    }

    private static func offline() throws {
        let h = try Harness(automatic: false, seed: fixture)
        h.start()
        try wait("offline data") { h.state.timetable != nil }
        try check(h.state.status == "本機班表" && h.state.warning == nil, "offline status")
        try check(h.state.timetable?.upcoming(.north, now: h.state.now, limit: 2).count == 2, "north")
        try check(h.state.timetable?.upcoming(.south, now: h.state.now, limit: 2).count == 2, "south")
        try check(h.mock.requests.isEmpty, "no request")
    }

    private static func yesterday() throws {
        let old = replace(fixture, day, "2026-11-30")
        let h = try Harness(automatic: false, seed: old)
        h.start()
        try wait("stale timetable loaded") { h.state.usesOldTimetable }
        try check(h.state.status == "舊班表 11/30", "yesterday is clearly labeled")
        try check(h.state.timetable?.upcoming(.north, now: h.state.now, limit: 1).first?.train.number == "0501",
                  "old timetable displays reference departures for the current local time of day")
        try check(try h.bytes() == old, "yesterday was preserved on disk")
    }

    private static func syncSuccess() throws {
        let http = GitHubTimetableHTTP(protocolClasses: [MockURLProtocol.self])
        MockURLProtocol.setReply(.init(chunks: [fixture.prefix(100), fixture.dropFirst(100)]))
        let h = try Harness(automatic: true, http: http)
        h.start()
        try wait("HTTP synced") { h.state.synced && !h.state.syncing }
        try check(try h.bytes() == fixture, "raw bytes written")
        try check(h.state.status == "已同步" && h.state.lastSuccess == today, "sync receipt")
        try check(MockURLProtocol.last?.url?.absoluteString ==
            "https://raw.githubusercontent.com/bowwowxx/thsr/main/timetable/2026-12-01-station-1020.json", "URL")
        try check(MockURLProtocol.last?.httpMethod == "GET" && MockURLProtocol.last?.httpBody == nil, "GET without body")
        try check(try FileManager.default.contentsOfDirectory(atPath: h.directory.path) == ["timetable.json"], "one file")
    }

    private static func networkErrors() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        var failures: [(Error, String)] = [
            (HTTPError.status(404, nil), "404"), (HTTPError.status(403, nil), "403"),
            (HTTPError.status(429, nil), "429"), (HTTPError.status(500, nil), "500")
        ]
        failures += [(URLError(.timedOut), "逾時"), (URLError(.cannotFindHost), "解析"),
                     (URLError(.serverCertificateUntrusted), "TLS")]
        for (index, pair) in failures.enumerated() {
            if index > 0 { h.store.synchronize() }
            let request = try h.receive(index + 1)
            try wait("shows active data while syncing") { h.state.syncing && h.state.timetable != nil }
            request.completion(.failure(pair.0))
            try wait("network warning \(pair.1)") { h.state.warning?.contains(pair.1) == true && !h.state.syncing }
            try check(h.state.status == "本機班表", "usable offline")
            try check(try h.bytes() == fixture, "disk untouched on transport failure")
        }
    }

    private static func invalidResponses() throws {
        let over = Data(repeating: 65, count: Timetable.limit + 1)
        let cases: [(MockURLProtocol.Reply, String)] = [
            (.init(headers: ["Content-Type": "text/html"], chunks: [Data("<html>".utf8)]), "網頁"),
            (.init(chunks: [Data("<html>".utf8)]), "JSON"),
            (.init(chunks: [Data()]), "JSON"),
            (.init(chunks: [Data("[]".utf8)]), "沒有"),
            (.init(chunks: [replace(fixture, day, "2026-12-02")]), "日期"),
            (.init(chunks: [replace(fixture, "1020", "1000")]), "站碼"),
            (.init(chunks: [replace(fixture, "\"Direction\":0", "\"Direction\":7")]), "欄位"),
            (.init(chunks: [replace(fixture, "18:03", "24:01")]), "時刻"),
            (.init(headers: ["Content-Length": "\(over.count)"], chunks: [over]), "2 MiB"),
            (.init(chunks: [over.prefix(1_050_000), over.dropFirst(1_050_000)]), "2 MiB"),
            (.init(code: 302, headers: ["Location": "https://example.invalid/"]), "302"),
            (.init(code: 304), "304"),
            (.init(error: URLError(.dnsLookupFailed)), "解析")
        ]
        let h = try Harness(automatic: false, seed: fixture, http: GitHubTimetableHTTP(protocolClasses: [MockURLProtocol.self]))
        h.start()
        try wait("fixture") { h.state.timetable != nil }
        for (reply, warning) in cases {
            MockURLProtocol.setReply(reply)
            h.store.synchronize()
            try wait("invalid response \(warning)") { h.state.warning?.contains(warning) == true && !h.state.syncing }
            try check(try h.bytes() == fixture, "bad HTTP never overwrites")
        }
        let retry = HTTPError.status(503, "Tue, 01 Dec 2026 10:10:00 GMT").retryDate(now: today)
        try check(retry == today.addingTimeInterval(600), "HTTP-date Retry-After")
    }

    private static func imports() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        try h.receive(1).completion(.success(fixture))
        try wait("initial receipt") { h.state.lastSuccess != nil }
        try check(try h.importBytes(Data("[bad]".utf8)) != nil, "invalid import rejected")
        try check(try h.bytes() == fixture && h.state.lastSuccess != nil, "invalid import preserved data and sync receipt")
        let different = replace(fixture, "0825", "0555")
        try check(try h.importBytes(different) == nil, "valid arbitrary name accepted")
        try check(try h.bytes() == different && h.state.timetable?.bytes == different, "import committed")
        try check(h.state.lastSuccess == nil && h.state.status == "本機班表", "new bytes have no stale receipt")
        h.store.synchronize()
        try h.receive(2).completion(.success(different))
        try wait("receipt for same bytes") { h.state.synced }
        try check(try h.importBytes(different) == nil, "explicit identical import")
        try check(h.state.lastSuccess == nil, "manual import clears receipt even with same payload")
        h.restart()
        try wait("loaded after restart") { h.state.timetable?.bytes == different }
        try check(h.state.lastSuccess == nil, "no stale receipt after restart")
    }

    private static func watcher() throws {
        let h = try Harness(automatic: false, seed: fixture, poll: 1.2)
        h.start()
        try wait("fixture") { h.state.timetable != nil }
        let different = replace(fixture, "0825", "0199")
        try different.write(to: h.file, options: .atomic)
        try wait("directory rename watcher before fallback", timeout: 1.1) { h.state.timetable?.bytes == different }
        let handle = try FileHandle(forWritingTo: h.file)
        try handle.truncate(atOffset: 0)
        handle.write(Data("{".utf8))
        try wait("in-place invalid copy", timeout: 3) { h.state.fileWarning != nil }
        try check(h.state.timetable?.bytes == different, "memory survives partial copy")
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        handle.write(fixture)
        try handle.close()
        try wait("in-place fallback reread") { h.state.fileWarning == nil && h.state.timetable?.bytes == fixture }
        try FileManager.default.removeItem(at: h.file)
        try wait("delete") { h.state.fileWarning?.contains("找不到") == true }
        try check(h.state.timetable != nil, "memory survives deletion")
        try FileManager.default.removeItem(at: h.directory)
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        try different.write(to: h.file, options: .atomic)
        try wait("directory and file restored") { h.state.fileWarning == nil && h.state.timetable?.bytes == different }
        try check(h.mock.requests.isEmpty, "Finder events never request network")
    }

    private static func calculations() throws {
        let t = try Timetable(fixture, now: today)
        let north = t.upcoming(.north, now: today, limit: 5)
        try check(north.map(\.train.number) == ["0501", "0502", "0639", "0912", "0529"], "ties and meaningful leading zero")
        try check(t.upcoming(.south, now: today, limit: 2).map(\.train.number) == ["0803", "0636"], "explicit direction")
        try check(t.upcoming(.north, now: today.addingTimeInterval(60), limit: 2).first?.train.number == "0639",
                  "exact departure removes both tied trains")
        try check(t.upcoming(.south, now: today.addingTimeInterval(660), limit: 5).count == 1, "one southbound")
        try check(t.upcoming(.south, now: today.addingTimeInterval(2580), limit: 5).isEmpty, "no invented trains")
        try check(t.upcoming(.north, now: today.addingTimeInterval(2580), limit: 5).count == 1, "other direction retained")
        let levels: [(Double, String, String, Countdown.Level)] = [
            (600.001, "11分", "10:01", .green), (600, "10分", "10:00", .yellow),
            (180.001, "4分", "03:01", .yellow), (180, "3分", "03:00", .red),
            (60, "1分", "01:00", .red), (59, "<1分", "00:59", .red), (0.1, "<1分", "00:01", .red)
        ]
        for (seconds, minutes, clock, level) in levels {
            let count = Countdown(seconds: seconds)
            try check(count.minutes == minutes && count.clock == clock && count.level == level, "countdown \(seconds)")
        }
        let fields = try JSONSerialization.jsonObject(with: fixture) as! [[String: Any]]
        let onlyNorth = try JSONSerialization.data(withJSONObject: [fields[1], fields[1]])
        let single = try Timetable(onlyNorth, now: today)
        try check(single.upcoming(.north, now: today, limit: 5).count == 1, "identical duplicate deduplicated")
        try check(single.upcoming(.south, now: today, limit: 5).isEmpty, "one direction allowed")
        var terminatesHere = fields[1]
        terminatesHere["EndingStationID"] = "1020"
        let terminal = try Timetable(JSONSerialization.data(withJSONObject: [terminatesHere, fields[4]]), now: today)
        try check(terminal.upcoming(.north, now: today, limit: 5).isEmpty, "terminal arrival has no departure")
        try check(terminal.upcoming(.south, now: today, limit: 5).count == 1, "other departures remain")
        var changed = fields[1]
        changed["DepartureTime"] = "18:19"
        try reject(JSONSerialization.data(withJSONObject: [fields[1], changed]))
        changed["TrainDate"] = "2026-12-02"
        try reject(JSONSerialization.data(withJSONObject: [fields[1], changed]))
        for malformed in ["18:60", "1:02", "18:3", "０８:０３", "18:03:00", "18:03\n"] {
            try reject(replace(fixture, "\"18:03\"", "\"\(malformed)\""))
        }
        try reject(replace(fixture, "0803", " "))
        try reject(replace(fixture, "\"0803\"", "803"))
    }

    private static func clockChanges() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        let initial = try h.receive(1)
        h.clock.set(date("2026-12-01T15:59:59Z"))
        h.store.wakeOrClockChange()
        try wait("refresh at clock change") { h.state.now == h.clock.read() }
        try check(h.state.day == day && TaipeiTime.timestamp(h.state.now) == "2026-12-01 23:59", "uses Taipei")
        h.clock.set(date("2026-12-01T16:00:00Z"))
        try wait("timer detects Taipei midnight") { h.state.day == "2026-12-02" && h.state.usesOldTimetable }
        try check(initial.cancelled, "old request cancelled")
        initial.completion(.success(fixture))
        let tomorrow = try h.receive(2)
        try check(tomorrow.day == "2026-12-02", "new day requested")
        let new = replace(fixture, day, "2026-12-02")
        tomorrow.completion(.success(new))
        try wait("new day's data") { h.state.synced }
        try check(try h.bytes() == new, "midnight old response ignored")
    }

    private static func events() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        try h.receive(1).completion(.failure(HTTPError.status(429, "45")))
        try wait("rate limit warning") { h.state.warning?.contains("429") == true }
        h.store.synchronize()
        try wait("Retry-After applies to manual") { h.state.warning?.contains("稍後重試") == true }
        try check(h.mock.requests.count == 1, "cooldown applies")
        h.clock.set(today.addingTimeInterval(46))
        h.store.networkChanged()
        h.store.networkChanged()
        let recovery = try h.receive(2)
        let changed = replace(fixture, "0825", "0677")
        recovery.completion(.success(changed))
        try wait("recovery synchronized") { h.state.synced && !h.state.syncing && h.state.timetable?.bytes == changed }
        h.store.synchronize()
        let manual = try h.receive(3)
        h.store.setAutomatic(false)
        try wait("auto disabled") { !h.state.automaticSync }
        try check(!manual.cancelled, "explicit manual continues")
        manual.completion(.success(changed))
        try wait("manual completed with auto off") { !h.state.syncing && h.state.status == "本機班表" }
        h.store.wakeOrClockChange()
        h.store.networkChanged()
        h.restart()
        spin(1.15)
        try check(!h.state.automaticSync && h.mock.requests.count == 3, "off persists across wake, network and launch")
        h.store.synchronize()
        try h.receive(4).completion(.success(changed))
        try wait("explicit sync after disabled restart") { !h.state.syncing && h.state.lastSuccess != nil }
        h.store.setAutomatic(true)
        let auto = try h.receive(5)
        h.store.setAutomatic(false)
        try wait("cancel automatic request") { auto.cancelled && !h.state.syncing }
        auto.completion(.success(fixture))
        spin(0.1)
        try check(try h.bytes() == changed, "cancelled autosync cannot overwrite")
    }

    private static func races() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        let first = try h.receive(1)
        for _ in 0..<10 { h.store.synchronize() }
        spin(0.12)
        try check(h.mock.requests.count == 1, "coalesced triggers")
        let imported = replace(fixture, "0825", "0901")
        try check(try h.importBytes(imported) == nil, "import during sync")
        try check(first.cancelled, "import cancelled stale request")
        h.store.synchronize()
        spin(0.12)
        try check(h.mock.requests.count == 1, "manual request waits for cancellation without overlapping")
        first.completion(.success(fixture))
        try check(try h.bytes() == imported, "old request could not override import")

        let second = try h.receive(2)
        let external = replace(fixture, "0825", "0921")
        try external.write(to: h.file, options: .atomic)
        second.completion(.success(fixture))
        try wait("response checked Finder state before commit") { h.state.timetable?.bytes == external }
        try check(try h.bytes() == external && h.state.lastSuccess == nil, "Finder replacement wins stale request")
    }

    private static func writeFailures() throws {
        let h = try Harness(automatic: true, seed: fixture, failWrite: true)
        h.start()
        let different = replace(fixture, "0825", "0411")
        try h.receive(1).completion(.success(different))
        try wait("write failed") { h.state.warning?.contains("無法寫入") == true }
        try check(try h.bytes() == fixture && h.state.timetable?.bytes == fixture, "keeps previous disk/cache")
        try check(!h.state.synced && h.state.lastSuccess == nil, "no false success")
        try check(try h.importBytes(different) != nil, "import reports write failure")
        let blocked = try Harness(automatic: false, blockDirectory: true)
        blocked.start()
        try wait("directory error") { blocked.state.warning != nil }
        try check(blocked.state.timetable == nil && blocked.state.status == "等待今日班表", "unusable directory")
    }

    private static func exitCancels() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        let running = try h.receive(1)
        h.store.stop()
        try check(running.cancelled, "stop cancels in-flight request")
        running.completion(.success(replace(fixture, "0825", "0423")))
        spin(0.12)
        try check(try h.bytes() == fixture, "no writes after stop")
    }

    private static func repeated() throws {
        let h = try Harness(automatic: true, seed: fixture)
        h.start()
        for i in 1...12 {
            if i != 1 { h.store.synchronize() }
            let time = today.addingTimeInterval(Double(i))
            h.clock.set(time)
            let payload = i <= 8 ? fixture : replace(fixture, "0825", "0420")
            try h.receive(i).completion(.success(payload))
            try wait("confirmation \(i)") { h.state.lastSuccess == time && h.state.synced && !h.state.syncing }
        }
        try check(h.writes == 1, "identical validated payloads did not rewrite")
        try check(try FileManager.default.contentsOfDirectory(atPath: h.directory.path) == ["timetable.json"], "no long-term temp files")
        let previous = h.state.lastSuccess
        h.restart()
        let afterRestart = try h.receive(13)
        try wait("persisted sync receipt on restart") { h.state.lastSuccess == previous }
        try h.bytes().write(to: h.file, options: .atomic)
        afterRestart.completion(.success(fixture))
        try wait("same bytes changed file identity") { h.state.lastSuccess == nil && h.state.status == "本機班表" }
    }

    private static func stationSelection() throws {
        let h = try Harness(automatic: false, seed: fixture)
        let taipei = Station.lookup("1000")!
        let taipeiData = replace(fixture, "1020", "1000")
        let taipeiFile = h.directory.appendingPathComponent(taipei.cacheName)
        try taipeiData.write(to: taipeiFile)
        h.start()
        try wait("defaults to Taoyuan") { h.state.station == .taoyuan && h.state.timetable != nil }
        h.store.selectStation(taipei)
        try wait("select Taipei cache") { h.state.station == taipei && h.state.timetable?.bytes == taipeiData }
        h.restart()
        try wait("station preference survives restart") { h.state.station == taipei && h.state.timetable?.bytes == taipeiData }
        try check(h.defaults.string(forKey: TimetableStore.stationKey) == "1000", "station persisted")
        try check(h.mock.requests.isEmpty, "offline station selection causes no network requests")
        try check(try h.importBytes(fixture) != nil, "Taoyuan cannot be imported into Taipei")
        try check(try Data(contentsOf: taipeiFile) == taipeiData && h.bytes() == fixture, "caches remain isolated")
        h.store.selectStation(.taoyuan)
        try wait("existing legacy cache still works") { h.state.station == .taoyuan && h.state.timetable?.bytes == fixture }
    }

    private static func dailyDownloads() throws {
        let h = try Harness(automatic: false, seed: fixture, holdRoutes: true)
        let taipei = Station.lookup("1000")!
        let taipeiFile = h.directory.appendingPathComponent(taipei.cacheName)
        let todayTaipei = replace(fixture, "1020", "1000")
        let yesterdayTaipei = replace(todayTaipei, day, "2026-11-30")
        let routeFile = h.directory.appendingPathComponent("routes.json")
        try yesterdayTaipei.write(to: taipeiFile)
        h.start()
        h.store.selectStation(taipei)
        try wait("selected station stale cache") { h.state.station == taipei && h.state.usesOldTimetable }
        h.store.synchronize()
        let missing = try h.receive(1)
        try check(missing.day == day && missing.download == .station(taipei), "selected station and Taipei day")
        try check(GitHubTimetableHTTP.url(day: missing.day, download: missing.download).path.hasSuffix(
            "/timetable/2026-12-01-station-1000.json"), "selected date/station URL")
        missing.completion(.failure(HTTPError.status(404, nil)))
        let routes = try h.receive(2)
        try check(routes.download == .routes && GitHubTimetableHTTP.url(day: routes.day, download: routes.download)
            .path.hasSuffix("/routes/2026-12-01.json"), "manual batch also downloads the correct routes file")
        routes.completion(.success(routesFixture))
        try wait("route success despite station 404") { h.state.routes?.bytes == routesFixture && !h.state.syncing }
        try check(h.state.usesOldTimetable && (try Data(contentsOf: taipeiFile)) == yesterdayTaipei, "404 kept previous station file")

        h.store.synchronize()
        try h.receive(3).completion(.success(todayTaipei))
        let unavailableRoutes = try h.receive(4)
        unavailableRoutes.completion(.failure(HTTPError.status(404, nil)))
        try wait("station succeeds without replacing routes") { h.state.timetable?.bytes == todayTaipei && !h.state.syncing }
        try check(try Data(contentsOf: taipeiFile) == todayTaipei && Data(contentsOf: routeFile) == routesFixture,
                  "both files are independent")
        try check(h.state.routeWarning?.contains("404") == true && h.state.lastSuccess != nil, "partial sync status")

        h.store.synchronize()
        let oldSelection = try h.receive(5)
        h.store.selectStation(.taoyuan)
        try wait("in-flight old station cancelled") { oldSelection.cancelled && h.state.station == .taoyuan }
        oldSelection.completion(.success(todayTaipei))
        h.store.synchronize()
        let newSelection = try h.receive(6)
        try check(newSelection.download == .station(.taoyuan), "request scoped to new selection")
        newSelection.completion(.success(fixture))
        try h.receive(7).completion(.success(routesFixture))
        try wait("batch completed") { !h.state.syncing && h.state.timetable?.bytes == fixture && h.state.routeWarning == nil }
        try check(try Data(contentsOf: taipeiFile) == todayTaipei, "old request cannot overwrite the new selection")
    }

    private static func routePositions() throws {
        let routes = try RouteTimetable(routesFixture, now: today)
        func position(_ train: String, at instant: String) -> TrainPosition? {
            routes.positions(at: date(instant)).first(where: { $0.number == train })
        }

        try check(position("0817", at: "2026-12-01T09:54:59Z") == nil, "before origin departure")
        try check(position("0817", at: "2026-12-01T09:55:00Z")?.position == 0, "origin point")
        try check(position("0817", at: "2026-12-01T10:02:30Z")?.position == 1.5, "moves past skipped stops")
        try check(position("0817", at: "2026-12-01T10:11:30Z")?.position == 3, "dwells at Taoyuan before departure")
        try check(position("0817", at: "2026-12-01T10:26:00Z")?.position == 7, "position between stations")
        try check(position("0817", at: "2026-12-01T10:40:00Z") == nil, "removed at destination arrival")
        let north = position("0108", at: "2026-12-01T10:13:30Z")
        try check(north?.position == 3 && north?.direction == .north, "northbound without a Taoyuan stop still appears")
        try check(position("0991", at: "2026-12-01T16:03:00Z") != nil, "overnight trip continues")
        try check(position("0991", at: "2026-12-01T16:33:00Z") == nil, "overnight trip ends")
        try check(position("0817", at: "2026-12-02T10:11:30Z")?.position == 3, "old route can play back at the same local time")
    }

    private static func routesImport() throws {
        let h = try Harness(automatic: false, seed: fixture)
        let routeFile = h.directory.appendingPathComponent("routes.json")
        h.start()
        try wait("station loaded") { h.state.timetable?.bytes == fixture }
        try check(try h.importBytes(routesFixture) == nil, "route JSON accepted via importer")
        try check(h.state.routes?.bytes == routesFixture, "route snapshot loaded")
        for invalid in [
            replace(routesFixture, "\"schema\": 1", "\"schema\": 2"),
            replace(routesFixture, "1020", "9999"),
            replace(routesFixture, "\"destination\": \"1070\"", "\"destination\": \"1040\""),
            replace(routesFixture, "18:12", "25:05"),
            replace(routesFixture, "\"direction\": 0", "\"direction\": 1"),
            replace(routesFixture, day, "2026-12-02")
        ] {
            try check(try h.importBytes(invalid) != nil, "bad full-line file rejected")
            try check(try Data(contentsOf: routeFile) == routesFixture && h.bytes() == fixture, "both caches protected")
        }
        h.restart()
        try wait("cached routes read after restart") { h.state.routes?.bytes == routesFixture }
        let nextDay = date("2026-12-02T10:00:00Z")
        h.clock.set(nextDay)
        h.store.wakeOrClockChange()
        try wait("both caches marked stale the following day") { h.state.usesOldRoutes && h.state.usesOldTimetable }
        try check(!h.state.synced && h.mock.requests.isEmpty, "can run offline without fetching previous dates")
    }


    private static func automaticRouteRepair() throws {
        let h = try Harness(automatic: true, seed: fixture, holdRoutes: true)
        let routeFile = h.directory.appendingPathComponent("routes.json")
        try routesFixture.write(to: routeFile)
        h.start()
        let initial = try h.receive(1)
        initial.completion(.success(fixture))
        try wait("uses current-day route cache") {
            h.state.synced && !h.state.syncing && h.state.routes?.bytes == routesFixture
        }
        try check(h.mock.requests.count == 1, "periodic sync can skip an intact route cache")

        try Data("{".utf8).write(to: routeFile, options: .atomic)
        try wait("route watcher saw damaged file") { h.state.routeWarning != nil }
        try check(h.state.routes?.bytes == routesFixture, "in-memory routes survive temporary disk damage")
        h.store.wakeOrClockChange()
        try h.receive(2).completion(.success(fixture))
        let repair = try h.receive(3)
        try check(repair.download == .routes, "automatic sync re-fetches damaged file")
        repair.completion(.success(routesFixture))
        try wait("route cache repaired") { !h.state.syncing && h.state.routeWarning == nil }
        try check(try Data(contentsOf: routeFile) == routesFixture, "restored original bytes")
    }


    private static func railwaySpeed() throws {
        var normal = RailwaySimulation()
        var fast = RailwaySimulation()
        var slow = RailwaySimulation()
        try check(fast.changeSpeed(by: 1) && !fast.changeSpeed(by: 1), "fast is the upper limit")
        try check(slow.changeSpeed(by: -1) && !slow.changeSpeed(by: -1), "slow is the lower limit")
        let startingPoint = normal.position
        for _ in 0..<30 { normal.advance(by: 1 / 60) }
        fast.advance(by: 0.5)
        slow.advance(by: 0.5)
        try check(abs((fast.position - startingPoint) - (normal.position - startingPoint) * 2) < 1e-9,
                  "fast train travels twice as far")
        try check(abs((slow.position - startingPoint) - (normal.position - startingPoint) / 2) < 1e-9,
                  "slow train travels half as far")
        let oldPosition = normal.position
        normal.advance(by: -1)
        normal.advance(by: .infinity)
        try check(normal.position == oldPosition, "ignores invalid elapsed time")
        normal.advance(by: .greatestFiniteMagnitude)
        try check(normal.position.isFinite, "elapsed time is bounded")
    }

    private static func railwayStop() throws {
        var railway = RailwaySimulation()
        try check(railway.requestStop() && !railway.requestStop(), "only one pending stop")
        railway.advance(by: 2)
        try check(railway.position == RailwaySimulation.station, "train stops at the platform")
        try check(railway.boardingProgress != nil && !railway.stopRequested, "boarding consumes request")
        try check(!railway.requestStop(), "boarding cannot schedule a duplicate stop")
        railway.advance(by: 1)
        try check(railway.position == RailwaySimulation.station, "dwell is stationary")
        try check((railway.boardingProgress ?? 0) > 0.3, "boarding progress moves while train is stationary")
        railway.advance(by: 2)
        try check(railway.phase == .running && railway.position > RailwaySimulation.station, "departs after boarding")
    }

    private static func railwayTurnaround() throws {
        var railway = RailwaySimulation()
        railway.advance(by: 3)
        try check(railway.position > RailwaySimulation.station && railway.requestStop(),
                  "request after station applies to the next train")
        railway.advance(by: 2.3)
        guard case .inTunnel = railway.phase else { throw TestFailure(description: "train did not reach the tunnel") }
        try check(railway.position > 1 && railway.heading == .right && railway.stopRequested,
                  "right tunnel hides the train and preserves the request")
        railway.advance(by: RailwaySimulation.tunnelDuration)
        try check(railway.heading == .left && railway.phase == .running, "new train exits toward the left")
        railway.advance(by: 3.4)
        try check(railway.position == RailwaySimulation.station && railway.boardingProgress != nil,
                  "train obeys the queued request on its return")
        railway.advance(by: 6.4)
        guard case .inTunnel = railway.phase else { throw TestFailure(description: "train did not reach the left tunnel") }
        try check(railway.position < 0 && railway.heading == .left, "left tunnel reached")
        railway.advance(by: RailwaySimulation.tunnelDuration)
        try check(railway.heading == .right && railway.phase == .running, "returns from the left tunnel")
    }

}
