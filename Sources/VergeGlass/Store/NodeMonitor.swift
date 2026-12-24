import Foundation
import Observation

extension ProxyItem {
    var canMonitor: Bool {
        !isGroup && !isBuiltInPolicy && !["Selector", "URLTest", "Fallback", "LoadBalance", "Relay"].contains(type)
    }
}

/// One timer for the nearest deadline, one bounded batch at a time. Closing a
/// window does not affect this object, only changes to the core session do.
@MainActor
@Observable
final class NodeMonitor {
    typealias Probe = @MainActor ([String]) async -> Void

    private(set) var followed = Set<String>()
    private(set) var history: [String: [NodeSample]] = [:]
    private(set) var scope: NodeScope?
    private(set) var ready = false
    private(set) var lastError: String?
    private(set) var checking = false
    var enabled: Bool {
        didSet {
            guard oldValue != enabled else { return }
            defaults.set(enabled, forKey: Self.preference)
            resetSchedule()
        }
    }

    @ObservationIgnored private let database: NodeHistory
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var deadlines: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var probe: Probe?
    @ObservationIgnored private var scheduleVersion: UInt64 = 0
    @ObservationIgnored private(set) var session: UInt64 = 0
    @ObservationIgnored private var loadingVersion: UInt64 = 0
    @ObservationIgnored private var modifying = Set<String>()
    private static let preference = "vergeglass.monitor.enabled"

    init(database: NodeHistory = NodeHistory(), defaults: UserDefaults = .standard, interval: Duration = .seconds(60)) {
        self.database = database
        self.defaults = defaults
        self.interval = interval
        self.enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
    }

    func use(_ next: NodeScope) async {
        guard next != scope || !ready else { return }
        loadingVersion &+= 1
        let version = loadingVersion
        session &+= 1
        ready = false
        scope = next
        resetSchedule()
        history.removeAll()
        followed.removeAll()
        modifying.removeAll()
        do {
            let snapshot = try await database.load(next)
            guard version == loadingVersion else { return }
            history = snapshot.history
            followed = snapshot.followed
            lastError = nil
            ready = true
            resetSchedule()
        } catch {
            if version == loadingVersion { lastError = error.localizedDescription }
        }
    }

    func connect(_ action: @escaping Probe) {
        probe = action
        resetSchedule()
    }

    func disconnect() {
        session &+= 1
        probe = nil
        resetSchedule()
    }

    func toggle(_ name: String) async {
        guard ready, let scope, modifying.insert(name).inserted else { return }
        let version = loadingVersion
        defer { if version == loadingVersion { modifying.remove(name) } }
        let adding = !followed.contains(name)
        do {
            try await database.setFollowed(adding, name: name, scope: scope)
            guard version == loadingVersion else { return }
            lastError = nil
            if adding {
                followed.insert(name)
                deadlines[name] = .now
            } else {
                followed.remove(name)
                deadlines[name] = nil
            }
            if !checking { armTimer() }
        } catch {
            if version == loadingVersion { lastError = error.localizedDescription }
        }
    }

    func clear(_ name: String) async {
        guard ready, let scope else { return }
        let version = loadingVersion
        let previous = history.removeValue(forKey: name)
        do {
            try await database.clear(scope, name: name)
            if version == loadingVersion { lastError = nil }
        } catch {
            guard version == loadingVersion else { return }
            if let previous { history[name] = previous + (history[name] ?? []) }
            lastError = error.localizedDescription
        }
    }

    func recent(_ name: String, limit: Int) -> [NodeSample] {
        guard let values = history[name] else { return [] }
        let cutoff = Date.now.addingTimeInterval(-NodeHistory.retention)
        return Array(values.suffix(limit).drop(while: { $0.time < cutoff }))
    }

    // Reuse the app's minute tick even while automatic checks are paused.
    func expireHistory(now: Date = .now) async {
        guard ready else { return }
        let cutoff = now.addingTimeInterval(-NodeHistory.retention)
        let expired = history.compactMap { key, samples in
            samples.first.map { $0.time < cutoff } == true ? key : nil
        }
        for name in expired {
            guard let samples = history[name] else { continue }
            let keep = samples.drop(while: { $0.time < cutoff })
            history[name] = keep.isEmpty ? nil : Array(keep)
        }
        do { try await database.pruneIfNeeded(now: now) }
        catch { lastError = error.localizedDescription }
    }

    func record(_ batch: [(String, NodeSample)], session expected: UInt64) async {
        guard ready, let scope, expected == session, !Task.isCancelled else { return }
        let items = batch.filter { name, sample in
            sample.source == .manual || (enabled && followed.contains(name))
        }
        guard !items.isEmpty else { return }
        let cutoff = Date.now.addingTimeInterval(-NodeHistory.retention)
        for (name, sample) in items {
            history[name, default: []].append(sample)
            if let values = history[name], let first = values.first, first.time < cutoff {
                history[name] = Array(values.drop(while: { $0.time < cutoff }))
            }
        }
        do {
            try await database.append(items, scope: scope)
            if expected == session { lastError = nil }
        } catch {
            if expected == session { lastError = error.localizedDescription }
        }
    }

    private func resetSchedule() {
        scheduleVersion &+= 1
        clockTask?.cancel()
        clockTask = nil
        checking = false
        deadlines.removeAll(keepingCapacity: true)
        guard enabled, ready, probe != nil else { return }
        let now = Date.now
        let instant = ContinuousClock.now
        for name in followed {
            // Do not send a duplicate probe just because the core reconnected.
            let previous = history[name]?.last(where: { $0.source == .scheduled })?.time
            let elapsed = max(0, now.timeIntervalSince(previous ?? .distantPast))
            let remaining = previous == nil ? Duration.zero : max(.zero, interval - .seconds(min(elapsed, 86400)))
            deadlines[name] = instant.advanced(by: remaining)
        }
        armTimer()
    }

    private func armTimer() {
        clockTask?.cancel()
        clockTask = nil
        guard ready, enabled, let probe, let next = deadlines.values.min() else { return }
        let version = scheduleVersion
        clockTask = Task { [weak self] in
            do { try await Task.sleep(until: next, tolerance: .milliseconds(100), clock: .continuous) }
            catch { return }
            guard let self, !Task.isCancelled, self.scheduleVersion == version else { return }
            let now = ContinuousClock.now
            let due = self.deadlines.compactMap { $0.value <= now ? $0.key : nil }.sorted()
            for name in due { self.deadlines[name] = now.advanced(by: self.interval) }
            self.checking = true
            await probe(due)
            guard !Task.isCancelled, self.scheduleVersion == version else { return }
            self.checking = false
            self.clockTask = nil
            self.armTimer()
        }
    }
}
