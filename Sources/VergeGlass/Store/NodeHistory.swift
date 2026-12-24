import CryptoKit
import Foundation
import SQLite3

struct NodeSample: Equatable, Sendable {
    enum Source: Int, Sendable { case manual, scheduled }
    enum Quality: String, CaseIterable, Sendable {
        case fast = "流畅", normal = "一般", slow = "较慢", failed = "失败"

        init(delay: Int?) {
            guard let delay, delay > 0 else { self = .failed; return }
            self = delay < 120 ? .fast : (delay < 280 ? .normal : .slow)
        }
    }

    let time: Date
    let delay: Int?
    let source: Source

    init(time: Date = .now, delay: Int, source: Source) {
        self.time = time
        self.delay = delay > 0 ? delay : nil
        self.source = source
    }

    var quality: Quality { Quality(delay: delay) }
}

struct NodeSummary: Equatable {
    let count: Int
    let failures: Int
    let average: Int?
    let best: Int?
    let worst: Int?

    var availability: Double? {
        count > 0 ? 100 * Double(count - failures) / Double(count) : nil
    }

    init(_ samples: [NodeSample]) {
        let values = samples.compactMap(\.delay)
        count = samples.count
        failures = count - values.count
        average = values.isEmpty ? nil : Int((values.reduce(0.0) { $0 + Double($1) } / Double(values.count)).rounded())
        best = values.min()
        worst = values.max()
    }
}

struct NodeScope: Equatable, Sendable {
    let key: String

    init(standalone: Bool, endpoint: CoreEndpoint, profile: String?) {
        let address: String
        if standalone { address = "standalone" }
        else {
            switch endpoint {
            case .unixSocket(let path): address = "unix:\(path)"
            case .http(let host, let port, _): address = "http:\(host):\(port)"
            }
        }
        let identity = address + "\u{0}" + (profile ?? "")
        key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct NodeSnapshot: Sendable {
    var followed = Set<String>()
    var history: [String: [NodeSample]] = [:]
}

/// The database lives outside the replaceable subscription library. It contains
/// node labels, timestamps, durations and measurement source, never credentials.
actor NodeHistory {
    static let retention: TimeInterval = 86_400
    private let file: URL
    private var db: Connection?
    private var lastPrune: Date?

    init(file: URL = StandalonePaths.root.appendingPathComponent("Monitoring/nodes.sqlite")) {
        self.file = file
    }

    private final class Connection {
        let handle: OpaquePointer

        init(_ url: URL) throws {
            let directory = url.deletingLastPathComponent()
            try StandalonePaths.createPrivate(directory)
            // Foundation shortens /private/var to /var. Canonicalize the
            // directory only so SQLite can still reject a symlink at the file.
            guard let path = realpath(directory.path, nil) else {
                throw RuntimeFailure("无法访问节点监控目录。")
            }
            defer { free(path) }
            let filename = String(cString: path) + "/" + url.lastPathComponent
            var ptr: OpaquePointer?
            let status = sqlite3_open_v2(filename, &ptr, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
            guard status == SQLITE_OK, let ptr else {
                sqlite3_close(ptr)
                throw RuntimeFailure("无法打开节点监控数据库。")
            }
            handle = ptr
            sqlite3_busy_timeout(ptr, 2000)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: filename)
            try exec("""
                CREATE TABLE IF NOT EXISTS watch (
                    scope TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(scope, name)
                );
                CREATE TABLE IF NOT EXISTS checks (
                    scope TEXT NOT NULL, name TEXT NOT NULL, time REAL NOT NULL,
                    delay INTEGER NOT NULL, source INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS checks_per_node ON checks(scope,name,time);
                CREATE INDEX IF NOT EXISTS checks_time ON checks(time);
                """)
        }

        deinit { sqlite3_close(handle) }

        func exec(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        var failure: RuntimeFailure { RuntimeFailure("无法读写监控记录，请检查存储空间和文件权限。") }

        func statement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure }
            defer { sqlite3_finalize(stmt) }
            try body(stmt)
        }

        func bind(_ stmt: OpaquePointer, _ index: Int32, _ text: String) throws {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(stmt, index, text, Int32(text.utf8.count), transient) == SQLITE_OK else { throw failure }
        }

        func step(_ stmt: OpaquePointer) throws -> Bool {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return false
            case SQLITE_ROW: return true
            default: throw failure
            }
        }
    }

    private func connection(now: Date) throws -> Connection {
        let db = try self.db ?? Connection(file)
        self.db = db
        if lastPrune == nil || now.timeIntervalSince(lastPrune ?? .distantPast) >= 3600 {
            try db.statement("DELETE FROM checks WHERE time < ?") { stmt in
                sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - Self.retention)
                _ = try db.step(stmt)
            }
            lastPrune = now
        }
        return db
    }

    func load(_ scope: NodeScope, now: Date = .now) throws -> NodeSnapshot {
        let db = try connection(now: now)
        var result = NodeSnapshot()
        try db.statement("SELECT name FROM watch WHERE scope = ?") { stmt in
            try db.bind(stmt, 1, scope.key)
            while try db.step(stmt) { result.followed.insert(String(cString: sqlite3_column_text(stmt, 0))) }
        }
        try db.statement("SELECT name,time,delay,source FROM checks WHERE scope = ? AND time >= ? ORDER BY name,time,rowid") { stmt in
            try db.bind(stmt, 1, scope.key)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970 - Self.retention)
            while try db.step(stmt) {
                let name = String(cString: sqlite3_column_text(stmt, 0))
                let sample = NodeSample(
                    time: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    delay: Int(sqlite3_column_int64(stmt, 2)),
                    source: NodeSample.Source(rawValue: Int(sqlite3_column_int(stmt, 3))) ?? .manual
                )
                result.history[name, default: []].append(sample)
            }
        }
        return result
    }

    func pruneIfNeeded(now: Date) throws {
        _ = try connection(now: now)
    }

    func setFollowed(_ enabled: Bool, name: String, scope: NodeScope) throws {
        let db = try connection(now: .now)
        let sql = enabled ? "INSERT OR IGNORE INTO watch VALUES (?,?)" : "DELETE FROM watch WHERE scope=? AND name=?"
        try db.statement(sql) { stmt in
            try db.bind(stmt, 1, scope.key)
            try db.bind(stmt, 2, name)
            _ = try db.step(stmt)
        }
    }

    func append(_ samples: [(String, NodeSample)], scope: NodeScope, now: Date = .now) throws {
        guard !samples.isEmpty else { return }
        let db = try connection(now: now)
        try db.exec("BEGIN IMMEDIATE")
        do {
            try db.statement("INSERT INTO checks(scope,name,time,delay,source) VALUES (?,?,?,?,?)") { stmt in
                for (name, sample) in samples {
                    sqlite3_reset(stmt)
                    try db.bind(stmt, 1, scope.key)
                    try db.bind(stmt, 2, name)
                    sqlite3_bind_double(stmt, 3, sample.time.timeIntervalSince1970)
                    sqlite3_bind_int64(stmt, 4, Int64(sample.delay ?? -1))
                    sqlite3_bind_int(stmt, 5, Int32(sample.source.rawValue))
                    _ = try db.step(stmt)
                }
            }
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
    }

    func clear(_ scope: NodeScope, name: String) throws {
        let db = try connection(now: .now)
        try db.statement("DELETE FROM checks WHERE scope=? AND name=?") { stmt in
            try db.bind(stmt, 1, scope.key)
            try db.bind(stmt, 2, name)
            _ = try db.step(stmt)
        }
    }
}
