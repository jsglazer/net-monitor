import DevStyleKit
import Foundation
import NetMonCore
import NetMonServices
import Observation

/// What the keyboard acts on.
enum FocusArea: CaseIterable {
    case networks, infrastructure, clients, map
}

/// The interface's state. It turns the monitor's model into a `Dashboard` and passes on what the user does.
@MainActor
@Observable
final class AppModel {
    let style = DevStyleStore()
    private(set) var monitor: Monitor
    private(set) var isReplay: Bool
    private(set) var dashboard = Dashboard()
    /// The dashboard's map, set only when it changes, so that ticking uptimes don't redraw it.
    private(set) var scene = MapScene()
    private(set) var state = ViewState()
    private(set) var camera = Camera()
    /// The box being dragged on the map, in the view's coordinates.
    private(set) var box: CGRect?
    var focus = FocusArea.infrastructure
    /// Goes up each time the filter field should take the keyboard.
    private(set) var filterFocusRequests = 0

    @ObservationIgnored private var refresher: Task<Void, Never>?
    @ObservationIgnored private var mapSize = CGSize.zero
    /// True until the user pans or zooms: the map keeps fitting its window.
    @ObservationIgnored private var followsMap = true
    @ObservationIgnored private var isVisible = true

    init(isReplay: Bool) {
        self.isReplay = isReplay
        monitor = Self.makeMonitor(isReplay: isReplay)
    }

    private static func makeMonitor(isReplay: Bool) -> Monitor {
        let time = SystemTime()
        if isReplay, let sample = try? Replay.makeMonitor(time: time) { return sample }
        let folder = URL.applicationSupportDirectory.appending(path: "net-monitor", directoryHint: .isDirectory)
        return Monitor(time: time, pinger: ICMPPinger(), credentials: KeychainStore(), store: FolderStore(folder: folder)) {
            PinnedHTTPClient(approvedCertificate: $0)
        }
    }

    func start() {
        monitor.start()
        refresh()
        refresher = Task { [weak self] in
            // ages and uptimes count up between polls
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if isVisible { refresh() }
            }
        }
    }

    func stop() {
        refresher?.cancel()
        monitor.stop()
    }

    func setReplay(_ isReplay: Bool) {
        monitor.stop()
        self.isReplay = isReplay
        state = ViewState()
        box = nil
        followsMap = true
        monitor = Self.makeMonitor(isReplay: isReplay)
        monitor.setVisible(isVisible)
        monitor.start()
        refresh()
    }

    func setVisible(_ isVisible: Bool) {
        self.isVisible = isVisible
        monitor.setVisible(isVisible)
        if isVisible { refresh() }
    }

    private func refresh() {
        let new = Dashboard(monitor.model, state, at: monitor.now)
        guard new != dashboard else { return }
        let hasNewBounds = new.scene.bounds != dashboard.scene.bounds
        dashboard = new
        if new.scene != scene { scene = new.scene }
        if hasNewBounds, followsMap { fit() }
    }

    // MARK: Selection and filter

    enum Origin { case list, map }

    func select(_ mac: MACAddress?, from origin: Origin = .list) {
        state.selection = mac
        state.group = []
        monitor.selection = mac
        let topology = monitor.model.topology
        if let mac, topology.isHub(mac) {
            state.chosenHubs = [mac]
            state.dimsOthers = true
        } else if origin == .map, let mac, let parent = topology.parents[mac] {
            // a client that is already listed changes nothing
            if state.chosenHubs.isEmpty || !dashboard.clients.contains(where: { $0.mac == mac }) {
                state.chosenHubs = [parent]
                state.dimsOthers = false
            }
        } else if mac == nil {
            state.chosenHubs = []
        }
        refresh()
    }

    /// Selects several devices together. They are not listed or dimmed by hub, only marked, so they can be moved.
    private func selectGroup(_ macs: Set<MACAddress>) {
        state.group = macs
        state.selection = nil
        monitor.selection = nil
        state.chosenHubs = []
        refresh()
    }

    /// Everything selected, whether one device or several.
    var allSelected: Set<MACAddress> { state.group.union(state.selection.map { [$0] } ?? []) }

    func isGrouped(_ mac: MACAddress) -> Bool { state.group.contains(mac) }

    /// ⇧-click: adds a device to the selection, or takes it out.
    func toggleSelected(_ mac: MACAddress) { finishGroup(allSelected.symmetricDifference([mac])) }

    /// Selects what the box touches, along with `kept`.
    func dragBox(from start: CGPoint, to end: CGPoint, keeping kept: Set<MACAddress>) {
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        self.box = box
        let corner = camera.toScene(box.origin)
        let area = CGRect(x: corner.x, y: corner.y, width: box.width / camera.scale, height: box.height / camera.scale)
        let macs = kept.union(scene.nodes(in: area))
        if macs != state.group || state.selection != nil { selectGroup(macs) }
    }

    func endBox() {
        box = nil
        finishGroup(state.group)
    }

    /// A group of one is an ordinary selection.
    private func finishGroup(_ macs: Set<MACAddress>) {
        if macs.count > 1 { selectGroup(macs) } else { select(macs.first, from: .map) }
    }

    /// ⌘-click: list the clients of several switches or access points together.
    func toggleChosen(_ mac: MACAddress) {
        guard monitor.model.topology.isHub(mac) else { return select(mac) }
        state.selection = mac
        state.group = []
        monitor.selection = mac
        state.dimsOthers = true
        if state.chosenHubs.remove(mac) == nil { state.chosenHubs.insert(mac) }
        refresh()
    }

    var filterText: String {
        get { state.filterText }
        set {
            state.filterText = newValue
            refresh()
        }
    }

    func focusFilter() { filterFocusRequests += 1 }

    func choose(_ network: NetworkChoice) {
        state.network = network
        // hubs the user didn't choose themselves would leave out most of the network
        if !state.dimsOthers { state.chosenHubs = [] }
        refresh()
    }

    /// Escape: first the filter, then the selection, then the network.
    func clear() {
        if !filterText.isEmpty {
            filterText = ""
        } else if allSelected.isEmpty, state.chosenHubs.isEmpty {
            choose(.all)
        } else {
            select(nil)
        }
    }

    func moveSelection(_ direction: MapScene.Direction) {
        switch focus {
        case .map:
            if let next = dashboard.scene.neighbour(of: state.selection, direction) {
                select(next, from: .map)
                reveal(next)
            }
        case .networks: stepNetwork(direction)
        case .infrastructure: step(dashboard.infrastructure, direction)
        case .clients: step(dashboard.clients, direction)
        }
    }

    private func step(_ list: [DeviceView], _ direction: MapScene.Direction) {
        guard direction == .up || direction == .down, !list.isEmpty else { return }
        guard let index = list.firstIndex(where: { $0.mac == state.selection }) else { return select(list[0].mac) }
        select(list[min(max(index + (direction == .down ? 1 : -1), 0), list.count - 1)].mac)
    }

    private func stepNetwork(_ direction: MapScene.Direction) {
        let choices = dashboard.networks.map(\.choice)
        guard direction == .up || direction == .down, let index = choices.firstIndex(of: dashboard.network) else { return }
        choose(choices[min(max(index + (direction == .down ? 1 : -1), 0), choices.count - 1)])
    }

    func moveFocus(by offset: Int) {
        let areas = FocusArea.allCases.filter { area in
            switch area {
            case .networks: shows(.networks)
            case .infrastructure: shows(.infrastructure)
            case .clients: shows(.clients)
            case .map: true
            }
        }
        let index = areas.firstIndex(of: focus) ?? 0
        focus = areas[(index + offset + areas.count) % areas.count]
    }

    // MARK: Map

    func setMapSize(_ size: CGSize) {
        guard size != mapSize else { return }
        mapSize = size
        if followsMap { fit() }
    }

    func fit() {
        followsMap = true
        camera = .fitting(dashboard.scene.bounds, in: mapSize)
    }

    func zoom(by factor: CGFloat, around point: CGPoint? = nil) {
        followsMap = false
        camera.zoom(by: factor, around: point ?? CGPoint(x: mapSize.width / 2, y: mapSize.height / 2))
    }

    func pan(by delta: CGSize) {
        followsMap = false
        camera.offset.x += delta.width
        camera.offset.y += delta.height
    }

    /// Brings a node into view without changing the zoom.
    private func reveal(_ mac: MACAddress) {
        guard let node = dashboard.scene.nodes.first(where: { $0.mac == mac }) else { return }
        let center = camera.toView(CGPoint(x: node.frame.midX, y: node.frame.midY))
        guard !CGRect(origin: .zero, size: mapSize).insetBy(dx: 60, dy: 40).contains(center) else { return }
        pan(by: CGSize(width: mapSize.width / 2 - center.x, height: mapSize.height / 2 - center.y))
    }

    func move(_ mac: MACAddress, to origin: CGPoint, isFinal: Bool) {
        // the map must not rescale under the pointer
        followsMap = false
        monitor.move(mac, with: isGrouped(mac) ? state.group.subtracting([mac]) : [], to: origin, isFinal: isFinal)
        refresh()
    }

    /// - Parameter movesPlaced: also moves what the user placed by hand.
    func tidy(movesPlaced: Bool = false) {
        let aspect = mapSize.height > 0 ? min(max(mapSize.width / mapSize.height, 1.2), 2.6) : LayoutMetrics.aspect
        monitor.tidy(aspect: aspect, movesPlaced: movesPlaced)
        refresh()
        fit()
    }

    // MARK: Settings

    func change(_ edit: (inout AppSettings) -> Void) {
        monitor.change(edit)
        refresh()
    }

    func shows(_ pane: Pane) -> Bool { !monitor.settings.hiddenPanes.contains(pane) }

    func setShows(_ pane: Pane, _ isShown: Bool) {
        change { settings in
            if isShown { settings.hiddenPanes.remove(pane) } else { settings.hiddenPanes.insert(pane) }
        }
    }

    var hidesOffline: Bool {
        get { monitor.settings.hidesOffline }
        set { change { $0.hidesOffline = newValue } }
    }

    var hubReach: HubReach {
        get { monitor.settings.hubReach }
        set { change { $0.hubReach = newValue } }
    }

    /// How many devices Tidy leaves where the user put them.
    var placedCount: Int { monitor.settings.savedPositions.count }

    /// Lets Tidy move the selected devices again.
    func releaseGroup() {
        let group = state.group
        change { settings in
            for mac in group { settings[device: mac].position = nil }
        }
    }

    func rename(_ mac: MACAddress, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change { $0[device: mac].name = trimmed.isEmpty ? nil : trimmed }
    }

    func canForget(_ mac: MACAddress) -> Bool { monitor.model.canForget(mac) }

    func forget(_ mac: MACAddress) {
        monitor.forget(mac)
        select(nil)
    }

    /// A client marked as infrastructure while online is expected to stay on, like other infrastructure.
    func setInfrastructure(_ view: DeviceView, _ isOn: Bool) {
        change { settings in
            settings[device: view.mac].isInfrastructure = isOn ? true : nil
            if isOn, settings[device: view.mac].alwaysOn == nil, view.status.health == .up { settings[device: view.mac].alwaysOn = true }
        }
    }
}

/// Maps the scene's coordinates to the view's.
struct Camera: Equatable {
    static let range: ClosedRange<CGFloat> = 0.12...2.5
    static let margin: CGFloat = 36

    var scale: CGFloat = 1
    var offset = CGPoint.zero

    func toView(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale + offset.x, y: point.y * scale + offset.y) }
    func toScene(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale) }

    mutating func zoom(by factor: CGFloat, around point: CGPoint) {
        let fixed = toScene(point)
        scale = min(max(scale * factor, Self.range.lowerBound), Self.range.upperBound)
        offset = CGPoint(x: point.x - fixed.x * scale, y: point.y - fixed.y * scale)
    }

    static func fitting(_ bounds: CGRect, in size: CGSize) -> Camera {
        guard bounds.width > 0, bounds.height > 0, size.width > 2 * margin, size.height > 2 * margin else { return Camera() }
        let fit = min((size.width - 2 * margin) / bounds.width, (size.height - 2 * margin) / bounds.height)
        let scale = min(max(fit, range.lowerBound), 1.2)
        return Camera(scale: scale, offset: CGPoint(x: size.width / 2 - bounds.midX * scale, y: size.height / 2 - bounds.midY * scale))
    }
}
