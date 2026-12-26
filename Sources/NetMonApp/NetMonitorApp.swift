import AppKit
import DevStyleKit
import NetMonCore
import SwiftUI

/// net-monitor: a read-only monitor for a UniFi home network.
@main
struct NetMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("net-monitor", id: "main") {
            RootView(model: delegate.model)
                .devStyle(delegate.model.style, requested: nil)
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1320, height: 860)
        .commands { MonitorCommands(model: delegate.model) }

        Settings {
            SettingsView(model: delegate.model)
                .devStyle(delegate.model.style, requested: nil)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `--replay` starts with the bundled sample network.
    let model = AppModel(isReplay: CommandLine.arguments.contains("--replay"))

    func applicationDidFinishLaunching(_: Notification) {
        // `swift run` starts a bare executable, which needs this to get a window and menus
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        model.start()
    }

    func applicationWillTerminate(_: Notification) { model.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }

    @objc private func willSleep() { model.monitor.setAsleep(true) }
    @objc private func didWake() { model.monitor.setAsleep(false) }
}

struct MonitorCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(model.isReplay ? "Close Sample Network" : "Open Sample Network") { model.setReplay(!model.isReplay) }
        }
        CommandGroup(after: .textEditing) {
            Button("Filter") { model.focusFilter() }.keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { model.zoom(by: 1.25) }.keyboardShortcut("+")
            Button("Zoom Out") { model.zoom(by: 0.8) }.keyboardShortcut("-")
            Button("Fit Map") { model.fit() }.keyboardShortcut("0")
            Button("Tidy Map") { model.tidy() }.keyboardShortcut("t", modifiers: [.command, .shift])
            Picker("Switch or AP Shows", selection: Binding(get: { model.hubReach }, set: { model.hubReach = $0 })) {
                ForEach(HubReach.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Hide Offline", isOn: Binding(get: { model.hidesOffline }, set: { model.hidesOffline = $0 }))
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            PaneToggles(model: model)
            Divider()
            DSStyleProfileMenu(store: model.style)
            Divider()
        }
        CommandMenu("Monitor") {
            Button("Try Again Now") { model.monitor.retry() }.keyboardShortcut("r")
        }
    }
}
