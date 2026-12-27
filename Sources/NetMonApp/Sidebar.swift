import DevStyleKit
import NetMonCore
import SwiftUI

struct Sidebar: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        VSplitView {
            if model.shows(.networks) {
                // tall enough for the header and up to seven networks; more scroll
                let height = 28 + 22 * CGFloat(min(model.dashboard.networks.count, 7))
                NetworkList(model: model).frame(minHeight: height, idealHeight: height, maxHeight: 260)
            }
            if model.shows(.infrastructure) {
                DeviceList(
                    model: model,
                    title: Pane.infrastructure.title,
                    detail: "",
                    devices: model.dashboard.infrastructure,
                    area: .infrastructure
                )
            }
            if model.shows(.clients) {
                DeviceList(
                    model: model, title: Pane.clients.title, detail: model.dashboard.clientsTitle, devices: model.dashboard.clients,
                    area: .clients
                )
            }
            if model.shows(.info) { InfoPane(model: model).frame(minHeight: 150, idealHeight: 300) }
            if model.shows(.events) { EventPane(model: model).frame(minHeight: 80, maxHeight: 220) }
        }
        .background(theme.color("bg"))
    }
}

/// All, then each network. Choosing one filters the lists and the map.
struct NetworkList: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: Pane.networks.title, detail: model.dashboard.network.title, isFocused: model.focus == .networks)
            ScrollView {
                VStack(spacing: 0) { ForEach(model.dashboard.networks) { row($0) } }
            }
        }
    }

    private func row(_ entry: NetworkEntry) -> some View {
        let isChosen = entry.choice == model.dashboard.network
        return HStack(spacing: theme.space) {
            Text(entry.choice.title).foregroundStyle(theme.color("fg")).truncationMode(.middle)
            Spacer(minLength: 4)
            Text("\(entry.count)").foregroundStyle(theme.color("muted"))
        }
        .font(theme.mono())
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(isChosen ? theme.color("accent-soft") : .clear)
        .overlay(alignment: .leading) { if isChosen, entry.choice != .all { theme.filterHighlight.frame(width: 3) } }
        .contentShape(Rectangle())
        .onTapGesture { choose(entry.choice) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.choice.title), \(entry.count) devices")
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose(entry.choice) }
    }

    private func choose(_ choice: NetworkChoice) {
        model.focus = .networks
        model.choose(choice)
    }
}

struct DeviceList: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel
    let title: String
    let detail: String
    let devices: [DeviceView]
    let area: FocusArea

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "\(title) (\(devices.count))", detail: detail, isFocused: model.focus == area)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(devices) { device in
                            DeviceRow(device: device, isSelected: isSelected(device))
                                .overlay(alignment: .leading) {
                                    if model.dashboard.filter.matches.contains(device.mac) { theme.filterHighlight.frame(width: 3) }
                                }
                                .onTapGesture { choose(device) }
                                .accessibilityAction { choose(device) }
                        }
                    }
                }
                .onChange(of: model.state.selection) { _, selection in
                    if let selection, devices.contains(where: { $0.mac == selection }) { proxy.scrollTo(selection) }
                }
            }
        }
        .frame(minHeight: 80, idealHeight: 220)
    }

    private func choose(_ device: DeviceView) {
        model.focus = area
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift) {
            model.toggleSelected(device.mac)
        } else if keys.contains(.command) {
            model.toggleChosen(device.mac)
        } else {
            model.select(device.mac)
        }
    }

    private func isSelected(_ device: DeviceView) -> Bool {
        model.allSelected.contains(device.mac) || (area == .infrastructure && model.state.chosenHubs.contains(device.mac))
    }
}

struct DeviceRow: View {
    @Environment(\.dsTheme) private var theme
    let device: DeviceView
    let isSelected: Bool

    var body: some View {
        HStack(spacing: theme.space) {
            Circle().fill(theme.color(device.status.health)).frame(width: 7, height: 7)
            Text(device.name).foregroundStyle(theme.color("fg")).truncationMode(.middle)
            Spacer(minLength: 4)
            if let note { Text(note).foregroundStyle(theme.color("muted")).font(theme.mono(0.74)) }
            Text(device.ip ?? "").foregroundStyle(theme.color("muted")).layoutPriority(1)
        }
        .font(theme.mono())
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(isSelected ? theme.color("accent-soft") : .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(device.name), \(note ?? device.statusText), \(device.ip ?? "no IP")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var note: String? { device.staleAge ?? (device.status.health == .up ? nil : device.statusText) }
}

struct InfoPane: View {
    @Environment(\.dsTheme) private var theme
    @State private var isRenaming = false
    @State private var isForgetting = false
    @State private var name = ""
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: Pane.info.title, detail: model.dashboard.selected?.name ?? "")
            ScrollView {
                if let device = model.dashboard.selected {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(model.dashboard.info) { row($0) }
                        controls(device).padding(.top, 6)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if !model.state.group.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(model.state.group.count) devices selected. Drag one of them on the map to move them all.")
                            .foregroundStyle(theme.color("muted"))
                        if model.state.group.contains(where: { model.monitor.settings[device: $0].position != nil }) {
                            Button("Let Tidy Move Them") { model.releaseGroup() }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Select a device").foregroundStyle(theme.color("muted")).padding(10).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                }
            }
            .font(theme.mono())
        }
    }

    private func row(_ row: InfoRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space) {
            Text(row.label).foregroundStyle(theme.color("muted")).frame(width: 100, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.value).foregroundStyle(theme.color("fg")).textSelection(.enabled)
                if let note = row.note { Text(note).font(theme.mono(0.74)).foregroundStyle(theme.color("muted")) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func controls(_ device: DeviceView) -> some View {
        Toggle("Always on (red when down)", isOn: Binding(
            get: { device.isAlwaysOn }, set: { isOn in model.change { $0[device: device.mac].alwaysOn = isOn } }
        ))
        if !device.role.isHub {
            Toggle("Treat as infrastructure", isOn: Binding(
                get: { device.isInfrastructure }, set: { model.setInfrastructure(device, $0) }
            ))
        }
        HStack {
            Button("Rename…") {
                name = device.name
                isRenaming = true
            }
            if model.monitor.settings[device: device.mac].position != nil {
                Button("Let Tidy Move It") { model.change { $0[device: device.mac].position = nil } }
            }
            if model.canForget(device.mac) { Button("Forget…") { isForgetting = true } }
        }
        .alert("Forget \(device.name)?", isPresented: $isForgetting) {
            Button("Forget This Device", role: .destructive) { model.forget(device.mac) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("UniFi no longer lists it. Its name, position and other settings here are deleted. Its past events stay in the log.")
        }
        .alert("Name on this Mac", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { model.rename(device.mac, name) }
            Button("Use UniFi's Name") { model.rename(device.mac, "") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nothing changes in UniFi.")
        }
    }
}

struct EventPane: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        let events = model.monitor.model.log.entries
        VStack(spacing: 0) {
            PaneHeader(title: Pane.events.title, detail: events.isEmpty ? "" : "\(events.count)")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(events.reversed()) { event in
                        HStack(alignment: .firstTextBaseline, spacing: theme.space) {
                            Text(event.at.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute()))
                                .foregroundStyle(theme.color("muted"))
                            Text(event.text).foregroundStyle(color(event.kind))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if let mac = event.mac { model.select(mac, from: .map) } }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(theme.mono(0.8))
        }
    }

    private func color(_ kind: NetworkEvent.Kind) -> Color {
        switch kind {
        case .down, .gatewayLost: theme.color("error")
        case .up, .gatewayRestored: theme.color("success")
        case .newDevice, .changedIP: theme.color("info")
        case .left, .joined: theme.color("fg")
        }
    }
}
