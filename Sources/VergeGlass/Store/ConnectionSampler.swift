import Foundation

/// A single serial sampler per backend keeps timing and date parsing off the UI actor.
actor ConnectionSampler {
    struct Report: Sendable {
        let connections: [LiveConnectionRow]
        let apps: [AppTrafficSummary]
    }

    private struct Previous {
        let start: String
        let startedAt: Date?
        let up: Int64
        let down: Int64
    }

    private var previous: [String: Previous] = [:]
    private var lastSample: Date?
    private let fractional: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser
    }()
    private let basic = ISO8601DateFormatter()

    func sample(_ connections: [ActiveConnection], at now: Date = .now) -> Report {
        let elapsed = max(now.timeIntervalSince(lastSample ?? now), 0.2)
        var next = [String: Previous](minimumCapacity: connections.count)
        var rows: [LiveConnectionRow] = []
        rows.reserveCapacity(connections.count)

        for connection in connections {
            let startedAt: Date?
            var up: Int64 = 0
            var down: Int64 = 0
            if let last = previous[connection.id], last.start == connection.start {
                startedAt = last.startedAt
                up = Int64(Double(max(0, connection.upload - last.up)) / elapsed)
                down = Int64(Double(max(0, connection.download - last.down)) / elapsed)
            } else {
                startedAt = fractional.date(from: connection.start) ?? basic.date(from: connection.start)
            }
            next[connection.id] = Previous(start: connection.start, startedAt: startedAt,
                                           up: connection.upload, down: connection.download)
            rows.append(LiveConnectionRow(connection: connection, upSpeed: up,
                                          downSpeed: down, startedAt: startedAt))
        }
        lastSample = now
        previous = next

        // Grouping preserves the global order, so expanded apps need no second sort.
        rows.sort {
            if $0.totalSpeed != $1.totalSpeed { return $0.totalSpeed > $1.totalSpeed }
            let lhs = $0.connection.download + $0.connection.upload
            let rhs = $1.connection.download + $1.connection.upload
            return lhs != rhs ? lhs > rhs : $0.id < $1.id
        }
        let groups = Dictionary(grouping: rows) { row in
            if let path = row.connection.metadata.processPath, !path.isEmpty { return path }
            return row.connection.displayProcess
        }
        var apps = groups.map { key, group in
            let first = group[0].connection
            var upload: Int64 = 0, download: Int64 = 0
            var upSpeed: Int64 = 0, downSpeed: Int64 = 0
            var hosts: [String: Int64] = [:]
            var proxies: [String: Int] = [:]
            for row in group {
                let connection = row.connection
                upload += connection.upload
                download += connection.download
                upSpeed += row.upSpeed
                downSpeed += row.downSpeed
                hosts[connection.displayHost, default: 0] += connection.download + connection.upload
                proxies[connection.exitProxy, default: 0] += 1
            }
            return AppTrafficSummary(
                id: key, processName: first.displayProcess, processPath: first.metadata.processPath,
                connectionCount: group.count, uploadTotal: upload, downloadTotal: download,
                upSpeed: upSpeed, downSpeed: downSpeed,
                topHosts: Self.ranked(hosts, limit: 3), primaryProxies: Self.ranked(proxies, limit: 2),
                connections: group
            )
        }
        apps.sort {
            if $0.totalSpeed != $1.totalSpeed { return $0.totalSpeed > $1.totalSpeed }
            return $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.id < $1.id
        }
        return Report(connections: rows, apps: apps)
    }

    private static func ranked<T: Comparable>(_ counts: [String: T], limit: Int) -> [String] {
        counts.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }.prefix(limit).map(\.key)
    }
}
