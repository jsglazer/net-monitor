import DevStyleKit
import NetMonCore
import NetMonServices
import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            ConnectionSettings(model: model).tabItem { Label("Connection", systemImage: "network") }
            DisplaySettings(model: model).tabItem { Label("Display", systemImage: "sidebar.left") }
            Form { DSStyleSettingsSection(store: model.style, appName: "net-monitor") }
                .formStyle(.grouped)
                .tabItem { Label("Style", systemImage: "paintpalette") }
        }
        .frame(width: 540, height: 420)
    }
}

private struct ConnectionSettings: View {
    @State private var address = ""
    @State private var key = ""
    let model: AppModel

    var body: some View {
        Form {
            if model.isReplay {
                Section {
                    Text("The sample network is open. Close it to set up your own gateway.")
                    Button("Close Sample Network") { model.setReplay(false) }
                }
            } else {
                Section {
                    TextField("Gateway address", text: $address, prompt: Text("the address of its web page"))
                    SecureField("API key", text: $key, prompt: Text("leave empty to keep the saved key"))
                    Button("Save and Connect", action: save).disabled(GatewayAddress(address) == nil)
                } footer: {
                    Text("""
                    Create the key in UniFi Network under Settings ▸ Integrations. It is stored only in your Keychain. \
                    net-monitor only reads: it can't send a request that changes anything.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Section("Approved certificate (SHA-256)") {
                    Text(model.monitor.settings.approvedCertificate ?? "None yet. The main window asks when you first connect.")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Section {
                    Button("Remove API Key", role: .destructive) { model.monitor.forgetKey() }
                    if let problem = model.monitor.storageProblem { Text(problem).font(.caption) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { address = model.monitor.settings.gateway ?? "" }
    }

    private func save() {
        guard let gateway = GatewayAddress(address) else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        model.monitor.configure(gateway: gateway, apiKey: trimmed.isEmpty ? nil : trimmed)
        key = ""
    }
}

private struct DisplaySettings: View {
    let model: AppModel

    var body: some View {
        Form {
            Section("Offline clients") {
                Stepper(value: Binding(
                    get: { model.monitor.settings.offlineDays }, set: { days in model.change { $0.offlineDays = days } }
                ), in: AppSettings.offlineDayRange) {
                    Text("Show clients seen in the last \(model.monitor.settings.offlineDays) days")
                }
                Toggle("Hide everything offline", isOn: Binding(get: { model.hidesOffline }, set: { model.hidesOffline = $0 }))
            }
            Section("Panes") { PaneToggles(model: model) }
            Section("Saved filters") {
                if model.monitor.settings.filters.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(model.monitor.settings.filters) { filter in
                    LabeledContent(filter.name) {
                        Text(filter.text).foregroundStyle(.secondary)
                        Button("Delete", role: .destructive) { model.change { $0.filters.removeAll { $0.name == filter.name } } }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct PaneToggles: View {
    let model: AppModel

    var body: some View {
        ForEach(Pane.allCases, id: \.self) { pane in
            Toggle(pane.title, isOn: Binding(get: { model.shows(pane) }, set: { model.setShows(pane, $0) }))
        }
    }
}
