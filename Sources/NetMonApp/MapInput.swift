import AppKit
import NetMonCore
import SwiftUI

/// Mouse, trackpad and keyboard, through AppKit (D13).
struct MapInput: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context _: Context) -> MapInputView { MapInputView(model: model) }
    func updateNSView(_: MapInputView, context _: Context) {}
}

final class MapInputView: NSView {
    private enum Drag {
        case pan
        case node(MACAddress, grab: CGSize)
        case box(keeping: Set<MACAddress>)
    }

    /// Movement below this is a click.
    private static let dragThreshold: CGFloat = 4

    private let model: AppModel
    private var drag: Drag?
    private var dragStart = CGPoint.zero
    private var hasMoved = false
    private var keyMonitor: Any?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    // MARK: Window

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard let newWindow else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: newWindow
        )
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handles(event) == true } ? nil : event
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // otherwise the filter field takes the keyboard at launch
        window?.initialFirstResponder = self
        window?.makeFirstResponder(self)
    }

    @objc private func occlusionChanged() { model.setVisible(window?.occlusionState.contains(.visible) == true) }

    // MARK: Keyboard

    /// Handles plain keys anywhere in the main window, except while text is being edited.
    private func handles(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil, !(window.firstResponder is NSText),
              event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        else { return false }
        switch event.specialKey {
        case .leftArrow: model.moveSelection(.left)
        case .rightArrow: model.moveSelection(.right)
        case .upArrow: model.moveSelection(.up)
        case .downArrow: model.moveSelection(.down)
        case .tab: model.moveFocus(by: 1)
        case .backTab: model.moveFocus(by: -1)
        default: return handles(event.charactersIgnoringModifiers ?? "")
        }
        return true
    }

    private func handles(_ character: String) -> Bool {
        switch character {
        case "/": model.focusFilter()
        case "\u{1B}": model.clear()
        case "+", "=": model.zoom(by: 1.25)
        case "-": model.zoom(by: 0.8)
        case "0": model.fit()
        case "h": model.hidesOffline.toggle()
        default: return false
        }
        return true
    }

    // MARK: Mouse

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        model.focus = .map
        dragStart = point(event)
        hasMoved = false
        let place = model.camera.toScene(dragStart)
        guard let node = model.dashboard.scene.nodes.last(where: { $0.frame.contains(place) }) else {
            if event.clickCount == 2 { model.fit() }
            let isPanning = event.modifierFlags.contains(.option)
            drag = isPanning ? .pan : .box(keeping: event.modifierFlags.contains(.shift) ? model.allSelected : [])
            return
        }
        if event.modifierFlags.contains(.shift) {
            model.toggleSelected(node.mac)
            drag = nil
            return
        }
        if event.modifierFlags.contains(.command) {
            model.toggleChosen(node.mac)
        } else if !model.isGrouped(node.mac) {
            // one of a group stays in it, so that dragging it moves them all
            model.select(node.mac, from: .map)
        }
        drag = .node(node.mac, grab: CGSize(width: place.x - node.frame.minX, height: place.y - node.frame.minY))
    }

    override func mouseDragged(with event: NSEvent) {
        let now = point(event)
        if !hasMoved, hypot(now.x - dragStart.x, now.y - dragStart.y) < Self.dragThreshold { return }
        hasMoved = true
        switch drag {
        case .pan: model.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
        case .node(let mac, let grab): move(mac, grab, to: now, isFinal: false)
        case .box(let kept): model.dragBox(from: dragStart, to: now, keeping: kept)
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .node(let mac, let grab):
            if hasMoved {
                move(mac, grab, to: point(event), isFinal: true)
            } else if model.isGrouped(mac) {
                model.select(mac, from: .map)
            }
        case .box(let kept):
            if hasMoved { model.endBox() } else if event.clickCount == 1, kept.isEmpty { model.select(nil) }
        case .pan, nil: break
        }
        drag = nil
    }

    /// The middle button pans, for a mouse without a trackpad's scrolling.
    override func otherMouseDragged(with event: NSEvent) { model.pan(by: CGSize(width: event.deltaX, height: event.deltaY)) }

    private func move(_ mac: MACAddress, _ grab: CGSize, to point: CGPoint, isFinal: Bool) {
        let place = model.camera.toScene(point)
        model.move(mac, to: CGPoint(x: place.x - grab.width, y: place.y - grab.height), isFinal: isFinal)
    }

    override func scrollWheel(with event: NSEvent) {
        // a trackpad pans; a mouse wheel, or ⌘ with either, zooms
        if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
            model.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        } else {
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
            model.zoom(by: 1 + min(max(step, -0.3), 0.3), around: point(event))
        }
    }

    override func magnify(with event: NSEvent) { model.zoom(by: 1 + event.magnification, around: point(event)) }
}
