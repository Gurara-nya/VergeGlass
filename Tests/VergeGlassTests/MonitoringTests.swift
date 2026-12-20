import Foundation
import Testing
@testable import VergeGlass

@Suite("Live monitoring and quick controls")
struct MonitoringTests {
    private func connection(_ id: String, host: String, down: Int64, up: Int64 = 0,
                            start: String = "2026-01-01T00:00:00.100Z") -> ActiveConnection {
        let meta = ConnectionMetadata(network: "tcp", type: nil, sourceIP: nil, destinationIP: nil,
                                      sourcePort: nil, destinationPort: nil, inboundName: nil, host: host,
                                      sniffHost: nil, process: "Viewer", processPath: "/bin/Viewer",
                                      remoteDestination: nil)
        return ActiveConnection(id: id, metadata: meta, upload: up, download: down, start: start,
                                chains: ["Node", "Selector"], rule: "Match", rulePayload: nil)
    }

    @Test("Per-connection rates and application totals agree across samples")
    func aggregation() async throws {
        let sampler = ConnectionSampler()
        let now = Date()
        let first = await sampler.sample([connection("a", host: "a", down: 100),
                                          connection("b", host: "b", down: 500)], at: now)
        #expect(first.connections.allSatisfy { $0.totalSpeed == 0 && $0.startedAt != nil })
        let second = await sampler.sample([connection("b", host: "b", down: 600, up: 60),
                                           connection("a", host: "a", down: 500, up: 30)],
                                          at: now.addingTimeInterval(2))
        let app = try #require(second.apps.first)
        #expect(app.connections == second.connections)
        #expect(app.connections.map(\.id) == ["a", "b"])
        #expect(app.connectionCount == 2)
        #expect(app.downSpeed == 250)
        #expect(app.upSpeed == 45)
        #expect(app.totalBytes == 1190)
        #expect(app.topHosts == ["b", "a"])
        #expect(app.primaryProxies == ["Selector"])
    }

    @Test("Counter resets, reused IDs and terminated connections never create spurious traffic")
    func resets() async {
        let sampler = ConnectionSampler()
        let now = Date()
        _ = await sampler.sample([connection("a", host: "a", down: 100)], at: now)
        let reset = await sampler.sample([connection("a", host: "a", down: 10)], at: now.addingTimeInterval(1))
        #expect(reset.connections.first?.totalSpeed == 0)
        let reused = await sampler.sample([connection("a", host: "b", down: 650, start: "2026-01-02T00:00:00Z")],
                                          at: now.addingTimeInterval(2))
        #expect(reused.connections.first?.totalSpeed == 0)
        #expect(reused.connections.first?.startedAt != nil)
        let empty = await sampler.sample([], at: now.addingTimeInterval(3))
        #expect(empty.apps.isEmpty && empty.connections.isEmpty)
        let back = await sampler.sample([connection("a", host: "a", down: 5000)], at: now.addingTimeInterval(4))
        #expect(back.connections.first?.totalSpeed == 0)
    }

    @Test("Tied rows stay in a stable order independent of socket ordering")
    func stableOrder() async {
        let sampler = ConnectionSampler()
        let a = connection("a", host: "a", down: 1)
        let b = connection("b", host: "b", down: 1)
        let first = await sampler.sample([b, a])
        let second = await sampler.sample([a, b])
        #expect(first.connections.map(\.id) == ["a", "b"])
        #expect(first.apps == second.apps)
    }

    @Test("The HUD only offers real nodes in the active manual selector")
    @MainActor
    func quickNodes() throws {
        let json = """
        {
          "GLOBAL":{"name":"GLOBAL","type":"Selector","all":["Outer","Inner","Inner"],"now":"Outer"},
          "Outer":{"name":"Outer","type":"Selector","all":["Inner","Auto","DIRECT"],"now":"Inner"},
          "Inner":{"name":"Inner","type":"Selector","all":["A","Auto","B","B","REJECT","DIRECT"],"now":"B"},
          "Auto":{"name":"Auto","type":"URLTest","all":["A","B"],"now":"A"},
          "A":{"name":"A","type":"Trojan"},
          "B":{"name":"B","type":"Vless"},
          "DIRECT":{"name":"DIRECT","type":"Direct"},
          "REJECT":{"name":"REJECT","type":"Reject"}
        }
        """
        let store = AppStore()
        store.proxies = try JSONDecoder().decode([String: ProxyItem].self, from: Data(json.utf8))
        let choices = try #require(store.quickNodeSelection)
        #expect(choices.nodes == ["A", "B"])
        #expect(choices.group.name == "Inner")
        #expect(choices.group.now == "B")
        store.proxies.removeAll()
        #expect(store.quickNodeSelection == nil)
    }

    @Test("Compact menu modes leave space for adjacent items")
    func menuBar() {
        #expect(MenuBarStyle.dualLine.statusWidth <= 60)
        #expect(MenuBarStyle.sparklineAndSpeed.statusWidth <= 82)
        #expect(MenuBarStyle.singleLine.statusWidth <= 88)
        #expect(!MenuBarStyle.iconOnly.showsSpeed)
        #expect(!MenuBarStyle.hidden.showsSpeed)
        #expect(MenuBarStyle.hidden.statusWidth == 0)
        #expect(ByteFormat.miniSpeed(999 * 1024 * 1024) == "999M")
        #expect(ByteFormat.compactSpeed(1024 * 1024 * 1024) == "1.0 G/s")
    }

    @Test("Chart scale includes upload spikes and hover indexes map to the plotted samples")
    func chart() {
        #expect(TrafficPlot.ceiling([]) == 16384)
        #expect(TrafficPlot.ceiling([TrafficSample(up: 20000, down: 50)]) == 32768)
        #expect(TrafficPlot.index(at: 0, width: 120, count: 60) == 0)
        #expect(TrafficPlot.index(at: 120, width: 120, count: 60) == 59)
        #expect(TrafficPlot.index(at: 60, width: 120, count: 60) == 30)
        #expect(TrafficPlot.index(at: 121, width: 120, count: 60) == nil)
        #expect(TrafficPlot.index(at: 30, width: 0, count: 60) == nil)
        #expect(TrafficPlot.index(at: 0, width: 1, count: 0) == nil)
    }
}
