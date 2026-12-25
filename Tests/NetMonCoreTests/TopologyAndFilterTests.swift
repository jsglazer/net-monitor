import Foundation
@testable import NetMonCore
import Testing

@Suite("Topology of 24 infrastructure devices and 73 clients")
struct TopologyTests {
    private let topology = Synthetic.topology

    @Test func size() {
        #expect(topology.nodes.count == 97)
        #expect(topology.root == hub(0))
        #expect(topology.detached.isEmpty)
    }

    @Test func clientsOfOneHub() {
        #expect(!Synthetic.clients(on: 3).isEmpty)
        #expect(topology.clients(of: hub(3)) == Synthetic.clients(on: 3).sorted())
    }

    @Test func clientsOfSeveralHubs() {
        #expect(topology.clients(ofAny: [hub(3), hub(7)]) == Synthetic.clients(on: 3, 7))
        #expect(topology.clients(ofAny: []).isEmpty)
    }

    @Test func everyPathStartsAtTheGateway() throws {
        for number in Synthetic.clientNumbers {
            let path = try #require(topology.path(to: client(number)))
            #expect(path.reachesGateway)
            #expect(path.nodes.first == hub(0))
            #expect(path.nodes.last == client(number))
            #expect(path.nodes.dropLast().allSatisfy(topology.isHub))
        }
        #expect(topology.path(to: hub(13))?.nodes == [hub(0), hub(1), hub(13)])
        #expect(topology.path(to: client(200)) == nil)
    }

    @Test("A missing uplink puts the device and all below it in Unplaced")
    func missingUplink() {
        let broken = Topology(Synthetic.nodes.map { node in
            node.mac == hub(1) ? Topology.Node(mac: node.mac, parent: mac(9, 9), isHub: true) : node
        })
        #expect(broken.detached == [hub(1)])
        #expect(broken.isUnplaced(hub(1)))
        #expect(broken.isUnplaced(hub(13)))
        #expect(broken.path(to: hub(13))?.nodes == [hub(1), hub(13)])
        #expect(broken.path(to: hub(13))?.reachesGateway == false)
        #expect(!broken.isUnplaced(hub(2)))
    }

    @Test("A cycle is broken at its lowest MAC, whatever order the data came in")
    func cycle() {
        func node(_ number: Int, _ parent: Int) -> Topology.Node { .init(mac: hub(number), parent: hub(parent), isHub: true) }
        let nodes = [Topology.Node(mac: hub(0), parent: nil, isHub: true, isGateway: true), node(1, 2), node(2, 3), node(3, 1), node(4, 3)]
            + [Topology.Node(mac: client(1), parent: hub(2), isHub: false)]
        let topology = Topology(nodes)
        #expect(topology == Topology(nodes.reversed()))
        #expect(topology.detached == [hub(1)])
        #expect(topology.path(to: client(1))?.nodes == [hub(1), hub(3), hub(2), client(1)])
        #expect(topology.path(to: hub(4))?.reachesGateway == false)
    }

    @Test("A device that names itself or a client as its parent is unplaced")
    func badParents() {
        let topology = Topology([
            .init(mac: hub(0), parent: nil, isHub: true, isGateway: true), .init(mac: hub(1), parent: hub(1), isHub: true),
            .init(mac: client(1), parent: client(2), isHub: false), .init(mac: client(2), parent: hub(0), isHub: false)
        ])
        #expect(topology.detached == [hub(1), client(1)])
    }
}

@Suite("Filters")
struct FilterTests {
    private let topology = Synthetic.topology
    private var subjects: [FilterSubject] {
        Synthetic.hubs.map { FilterSubject(mac: hub($0), names: [Synthetic.hubName($0)], ip: "192.0.2.\($0 + 1)", uptime: 90000) }
            + Synthetic.clientNumbers.map { number in
                FilterSubject(
                    mac: client(number), names: number == 5 ? ["Desk Mac", "macbook.local"] : ["client-\(number)"],
                    ip: "198.51.100.\(number + 1)", uptime: number < 3 ? Double(number + 1) * 149 : 7200
                )
            }
    }

    private func run(_ text: String) -> FilterResult { Filter(text).evaluate(subjects, in: topology) }

    @Test("What is on SW02?")
    func onSwitch() {
        let expected = Synthetic.clients(on: 2)
        #expect(!expected.isEmpty)
        #expect(run("on SW02").matches == expected)
        #expect(run("  ON sw02 ").matches == expected)
        #expect(run("on SW02").lit == expected.union([hub(0), hub(2)]))
    }

    @Test func onSeveralSwitches() {
        #expect(run("on SW02,SW03").matches == Synthetic.clients(on: 2, 3))
        #expect(run("on SW02 , sw03,").matches == Synthetic.clients(on: 2, 3))
        let partly = run("on SW02,SW99")
        #expect(partly.message == "No switch or access point named SW99")
        #expect(partly.matches == Synthetic.clients(on: 2))
    }

    @Test("Path to macbook.local", arguments: ["path macbook.local", "path MACBOOK", "path Desk Mac", "path 198.51.100.6"])
    func path(_ text: String) {
        let expected = topology.path(to: client(5))?.nodes ?? []
        #expect(expected.count >= 3)
        #expect(run(text).matches == Set(expected))
        #expect(run(text).lit == Set(expected))
    }

    @Test("Uptime under 0:05:00")
    func uptime() {
        #expect(run("uptime < 0:05:00").matches == [client(0), client(1)])
        #expect(run("uptime<0:05:00").matches == [client(0), client(1)])
        #expect(run("uptime <= 5m").matches == [client(0), client(1)])
        #expect(run("uptime > 1:00:00:00").matches == Set(Synthetic.hubs.map(hub)))
    }

    @Test("A device with no known uptime never matches an uptime filter")
    func unknownUptime() {
        let subject = FilterSubject(mac: client(1), names: ["x"])
        #expect(Filter("uptime < 9d").evaluate([subject], in: topology).matches.isEmpty)
    }

    @Test("Lookup by name, hostname, IP or MAC in any common format", arguments: [
        "macbook", "MACBOOK.local", "198.51.100.6", "02:00:00:02:00:05", "02-00-00-02-00-05", "020000020005", "0200.0002.0005", "02:00:05"
    ])
    func text(_ query: String) {
        #expect(run(query).matches.contains(client(5)))
        // .6 is also the start of .60 to .69
        #expect(run(query).matches.count == 1 || query == "198.51.100.6")
    }

    @Test func durations() {
        #expect(Filter.seconds("0:05:00") == 300)
        #expect(Filter.seconds("2:03:04:05") == 183_845)
        #expect(Filter.seconds("90s") == 90)
        for bad in ["", "5", "5:00", "0:60:00", "0:00:60", "a:b:c", "-1:00:00", "m", "1::0"] {
            #expect(Filter.seconds(bad) == nil, "\(bad)")
        }
    }

    @Test("An incomplete filter dims nothing and says why")
    func invalid() {
        let result = run("uptime < soon")
        #expect(!result.isActive)
        #expect(result.message != nil)
        #expect(!result.isDimmed(client(9)))
        #expect(run("").message == nil)
        #expect(Filter("on") == .text("on"))
        #expect(Filter("uptime") == .text("uptime"))
    }

    @Test func noMatches() {
        let result = run("nothing-like-this")
        #expect(result.isActive)
        #expect(result.message == "No matches")
        #expect(result.isDimmed(hub(0)))
    }

    @Test("An exact name wins over names that contain it")
    func exact() {
        let hubs = [FilterSubject(mac: hub(1), names: ["SW1"]), FilterSubject(mac: hub(13), names: ["SW13"])]
        let clients = subjects.filter { !topology.isHub($0.mac) }
        #expect(Filter("on SW1").evaluate(hubs + clients, in: topology).matches == Synthetic.clients(on: 1))
    }
}
