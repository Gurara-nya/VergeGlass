import Foundation
import Testing
@testable import VergeGlass

private actor MeasurementCore: ProxyCoreClient {
    nonisolated let endpoint: CoreEndpoint = .unixSocket(path: "/unit-test/not-connected")
    private(set) var checks: [(String, Date)] = []
    private(set) var changes = 0
    private(set) var peak = 0
    private var busy = 0

    func measureDelay(proxy: String, testURL: String, timeoutMs: Int) async throws -> Int {
        checks.append((proxy, .now))
        busy += 1
        peak = max(peak, busy)
        defer { busy -= 1 }
        try await Task.sleep(for: .milliseconds(20))
        if proxy == "cancelled" { throw CoreClientError.cancelled }
        if proxy == "disconnected" { throw CoreClientError.connectionFailed("test") }
        if proxy == "offline" { throw CoreClientError.timeout }
        return 62
    }

    func fetchProxies() async throws -> [String: ProxyItem] {
        var values = [String: ProxyItem]()
        for name in ["A", "B", "C", "D", "E", "offline", "cancelled", "disconnected", "DIRECT"] {
            values[name] = ProxyItem(name: name, type: name == "DIRECT" ? "Direct" : "Vless",
                now: nil, all: nil, alive: true, udp: true, tfo: nil, hidden: nil, icon: nil, testUrl: nil, history: nil)
        }
        values["Group"] = ProxyItem(name: "Group", type: "Selector", now: "A",
            all: ["A", "B", "B", "C", "D", "E", "offline", "DIRECT"],
            alive: true, udp: nil, tfo: nil, hidden: nil, icon: nil, testUrl: nil, history: nil)
        return values
    }

    func fetchVersion() async throws -> CoreVersion { CoreVersion(meta: true, version: "example") }
    func fetchConfig() async throws -> CoreConfig { try JSONDecoder().decode(CoreConfig.self, from: Data("{}".utf8)) }
    func patchConfig(_ patch: ConfigPatch) async throws { changes += 1 }
    func reloadConfig(payload: String, force: Bool) async throws { changes += 1 }
    func selectProxy(group: String, proxy: String) async throws { changes += 1 }
    func fetchConnections() async throws -> ConnectionsSnapshot { throw CancellationError() }
    func closeConnection(id: String) async throws {}
    func closeAllConnections() async throws {}
    func fetchRules() async throws -> [RuleItem] { [] }
    func flushFakeIP() async throws {}
    nonisolated func trafficStream() -> AsyncThrowingStream<TrafficPayload, Error> { AsyncThrowingStream { _ in } }
    nonisolated func memoryStream() -> AsyncThrowingStream<MemoryInfo, Error> { AsyncThrowingStream { _ in } }
    nonisolated func logStream(level: LogLevel) -> AsyncThrowingStream<RawLogPayload, Error> { AsyncThrowingStream { _ in } }
}

@Suite("Per-profile latency monitoring")
struct NodeMonitorTests {
    private let first = NodeScope(standalone: true, endpoint: .autoDetected, profile: "alpha")
    private let second = NodeScope(standalone: true, endpoint: .autoDetected, profile: "beta")

    private var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test("Failures have a separate color and do not count as fast or alter the mean")
    func metrics() {
        let values = [-1, 0, 1, 119, 120, 279, 280, 700].map { NodeSample(delay: $0, source: .manual) }
        #expect(values.map(\.quality) == [.failed, .failed, .fast, .fast, .normal, .normal, .slow, .slow])
        let stats = NodeSummary(values)
        #expect(stats.availability == 75)
        #expect(stats.average == 250)
        #expect(stats.worst == 700 && stats.best == 1)
        #expect(NodeSummary([]).availability == nil)
        #expect(NodeSummary(Array(values.prefix(2))).average == nil)
    }

    @Test("History and favorites survive a reopen, are scoped to the backend and expire after 24 h")
    func disk() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("checks.sqlite")
        let oldDB = NodeHistory(file: file)
        let name = "Paris / 用户 'A'"
        let now = Date()
        try await oldDB.setFollowed(true, name: name, scope: first)
        try await oldDB.append([
            (name, NodeSample(time: now.addingTimeInterval(-86402), delay: 16, source: .manual)),
            (name, NodeSample(time: now.addingTimeInterval(-30), delay: -1, source: .scheduled)),
            (name, NodeSample(time: now, delay: 63, source: .manual))
        ], scope: first)
        let newDB = NodeHistory(file: file)
        let state = try await newDB.load(first, now: now)
        #expect(state.followed == [name])
        #expect(state.history[name]?.map(\.delay) == [nil, 63])
        let other = try await newDB.load(second)
        #expect(other.history.isEmpty && other.followed.isEmpty)
        #expect(first != NodeScope(standalone: false, endpoint: .autoDetected, profile: "alpha"))
        try await newDB.clear(first, name: name)
        let cleared = try await newDB.load(first)
        #expect(cleared.history.isEmpty)
        #expect(cleared.followed.contains(name))
    }

    @Test("Pause, unfollow and profile changes ignore stale scheduled samples")
    @MainActor func sessions() async throws {
        let dir = directory
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: id) }
        let monitor = NodeMonitor(database: NodeHistory(file: dir.appendingPathComponent("checks")), defaults: defaults)
        await monitor.use(first)
        let token = monitor.session
        await monitor.toggle("A")
        monitor.enabled = false
        await monitor.record([("A", NodeSample(delay: 1, source: .scheduled))], session: token)
        #expect(monitor.history.isEmpty)
        await monitor.record([("A", NodeSample(delay: 2, source: .manual))], session: token)
        monitor.enabled = true
        await monitor.toggle("A")
        await monitor.record([("A", NodeSample(delay: 3, source: .scheduled))], session: token)
        #expect(monitor.history["A"]?.map(\.delay) == [2])
        await monitor.use(second)
        await monitor.record([("A", NodeSample(delay: 4, source: .manual))], session: token)
        #expect(monitor.history.isEmpty)
        await monitor.use(first)
        #expect(monitor.history["A"]?.map(\.delay) == [2])
        #expect(monitor.followed.isEmpty)
        monitor.enabled = false
        await monitor.expireHistory(now: Date.now.addingTimeInterval(86_401))
        #expect(monitor.history.isEmpty)
        let reopened = try await NodeHistory(file: dir.appendingPathComponent("checks")).load(first)
        #expect(reopened.history.isEmpty)
    }

    @Test("A symlink at the database file is never opened")
    func symlink() async throws {
        let dir = directory
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let existing = dir.appendingPathComponent("original")
        try Data().write(to: existing)
        let file = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: existing)
        let database = NodeHistory(file: file)
        await #expect(throws: RuntimeFailure.self) { try await database.load(first) }
        #expect(try Data(contentsOf: existing).isEmpty)
    }

    @Test("Unfollow and disconnect stop timers, auto checks never include policies")
    @MainActor func stopTimers() async throws {
        let dir = directory
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: id) }
        let monitor = NodeMonitor(database: NodeHistory(file: dir.appendingPathComponent("checks")),
                                  defaults: defaults, interval: .milliseconds(180))
        let core = MeasurementCore()
        let store = AppStore(customClient: core, profileManager: ProfileManager(baseDirectory: dir), nodeMonitor: monitor)
        store.setMainWindowVisible(false)
        store.start()
        defer { store.stopAllTasks() }
        for _ in 0..<150 {
            if store.connectionState.isConnected && monitor.ready { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(monitor.ready && store.connectionState.isConnected)
        monitor.enabled = false
        let targets = ["A", "B", "C", "D", "E", "offline"]
        for name in targets + ["Group", "missing", "DIRECT"] { await monitor.toggle(name) }
        monitor.enabled = true
        for _ in 0..<100 {
            if monitor.history.count == targets.count { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        for name in targets { await monitor.toggle(name) }
        try await Task.sleep(for: .milliseconds(350))
        #expect(await core.checks.map(\.0).sorted() == targets)
        #expect(await core.peak <= 4)
        #expect(monitor.history["offline"]?.last?.quality == .failed)
        #expect(await core.changes == 0)
        store.stopAllTasks()
        await monitor.toggle("B")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await core.checks.count == targets.count)
        await store.shutdown()
    }

    @MainActor private func exercise(interval: Duration, realTime: Bool) async throws {
        let dir = directory
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: id) }
        let db = NodeHistory(file: dir.appendingPathComponent("checks"))
        let monitor = NodeMonitor(database: db, defaults: defaults, interval: interval)
        let core = MeasurementCore()
        let store = AppStore(customClient: core, profileManager: ProfileManager(baseDirectory: dir), nodeMonitor: monitor)
        store.setMainWindowVisible(false)
        store.start()
        defer { store.stopAllTasks() }
        for _ in 0..<100 {
            if store.connectionState.isConnected && monitor.ready { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(store.connectionState.isConnected)
        try #require(monitor.ready)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await core.checks.isEmpty)
        await monitor.toggle("A")
        let deadline = ContinuousClock.now.advanced(by: interval + .seconds(4))
        while (monitor.history["A"]?.count ?? 0) < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        monitor.enabled = false
        let checks = await core.checks
        #expect(checks.map(\.0) == ["A", "A"])
        guard checks.count == 2 else { return }
        let delta = checks[1].1.timeIntervalSince(checks[0].1)
        if realTime {
            print("Background checks separated by \(delta) seconds")
            #expect(delta >= 59 && delta < 64)
        }
        let group = try #require(store.proxies["Group"])
        await store.testGroupDelays(group: group)
        #expect(monitor.history["A"]?.count == 3)
        #expect(monitor.history["B"]?.count == 1)
        #expect(monitor.history["offline"]?.last?.quality == .failed)
        #expect(monitor.history["DIRECT"] == nil)
        await store.testDelay(for: "cancelled")
        await store.testDelay(for: "disconnected")
        #expect(monitor.history["cancelled"] == nil)
        #expect(monitor.history["disconnected"] == nil)
        #expect(await core.changes == 0)
        #expect(await core.peak <= 6)
        #expect(store.testingProxies.isEmpty)
        await store.shutdown()
    }

    @Test("Background checks start on follow, group tests deduplicate and do not switch routes")
    @MainActor func background() async throws {
        try await exercise(interval: .milliseconds(350), realTime: false)
    }

    @Test("Opt-in wall-clock check under a hidden window")
    @MainActor func fullMinute() async throws {
        guard ProcessInfo.processInfo.environment["VG_MONITOR_MINUTE"] == "1" else { return }
        try await exercise(interval: .seconds(60), realTime: true)
    }
}
