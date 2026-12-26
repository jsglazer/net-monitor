import DevStyleKit
import NetMonCore
import NetMonServices
import SwiftUI

struct RootView: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ViewBar(model: model)
            theme.color("border").frame(height: 1)
            HSplitView {
                if Pane.allCases.contains(where: model.shows) {
                    Sidebar(model: model).frame(minWidth: 310, idealWidth: 340, maxWidth: 460)
                }
                VStack(spacing: 0) {
                    FilterBar(model: model)
                    theme.color("border").frame(height: 1)
                    ZStack {
                        MapView(model: model)
                        ConnectionNotice(model: model)
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
            theme.color("border").frame(height: 1)
            StatusBar(model: model)
        }
        .background(theme.color("bg"))
    }
}

struct FilterBar: View {
    @Environment(\.dsTheme) private var theme
    @FocusState private var isFocused: Bool
    @State private var isNaming = false
    @State private var name = ""
    let model: AppModel

    var body: some View {
        HStack(spacing: theme.space) {
            Text("/").foregroundStyle(model.dashboard.filter.isActive ? theme.filterHighlight : theme.color("muted"))
            TextField("on SW02    path macbook.local    uptime < 0:05:00    or a name, IP or MAC", text: Binding(
                get: { model.filterText }, set: { model.filterText = $0 }
            ))
            .textFieldStyle(.plain)
            .foregroundStyle(theme.color("fg"))
            .focused($isFocused)
            .onKeyPress(.escape) {
                if model.filterText.isEmpty { isFocused = false } else { model.filterText = "" }
                return .handled
            }
            .onSubmit { isFocused = false }
            .accessibilityLabel("Filter")
            if let message = model.dashboard.filter.message {
                Text(message).foregroundStyle(theme.color("warning")).lineLimit(1)
            } else if model.dashboard.filter.isActive {
                Text("\(model.dashboard.filter.matches.count) matching").foregroundStyle(theme.filterHighlight)
            }
            Menu("Filters") {
                ForEach(model.monitor.settings.filters) { saved in
                    Button("\(saved.name)  (\(saved.text))") { model.filterText = saved.text }
                }
                if !model.monitor.settings.filters.isEmpty { Divider() }
                Button("Save This Filter…") {
                    name = model.filterText
                    isNaming = true
                }
                .disabled(!model.dashboard.filter.isActive)
            }
            .fixedSize()
        }
        .font(theme.mono())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.color("panel"))
        .overlay(alignment: .bottom) { if model.dashboard.filter.isActive { theme.filterHighlight.frame(height: 2) } }
        .onChange(of: model.filterFocusRequests) { isFocused = true }
        .alert("Save this filter as", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Save") {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { model.change { $0.save(SavedFilter(name: trimmed, text: model.filterText)) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A filter with the same name is replaced.")
        }
    }
}

struct StatusBar: View {
    @Environment(\.dsTheme) private var theme
    let model: AppModel

    var body: some View {
        let (text, color) = connection
        HStack(spacing: theme.space * 2) {
            Label { Text(text) } icon: { Circle().fill(theme.color(color)).frame(width: 8, height: 8) }
            if model.isReplay { Text("sample network").foregroundStyle(theme.color("info")) }
            if let problem = model.monitor.storageProblem { Text(problem).foregroundStyle(theme.color("error")) }
            Spacer(minLength: 0)
            Text(model.hidesOffline ? "offline hidden" : "")
            Text("/ filter   Tab pane   arrows move   0 fit   h hide offline")
        }
        .font(theme.mono(0.78))
        .foregroundStyle(theme.color("muted"))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(theme.color("panel"))
    }

    private var connection: (String, String) {
        switch model.monitor.connection {
        case .notConfigured: ("Not set up", "muted")
        case .connecting: ("Connecting…", "info")
        case .connected:
            switch model.monitor.legacyState {
            case .failing: ("Connected; bandwidth unavailable, links are the last known", "warning")
            case .refused: ("Connected; the key can't read bandwidth, links are the last known", "warning")
            case .unknown, .working: ("Connected", "success")
            }
        case .lost(let reason): ("Gateway not reached: \(reason) What you see is the last known state.", "error")
        case .refused: ("The gateway refused the API key; polling has stopped", "error")
        case .rateLimited(let until): (
                "The gateway asked for a pause until \(until.formatted(date: .omitted, time: .shortened))",
                "warning"
            )
        case .certificateUnapproved: ("Waiting for you to approve the certificate", "warning")
        case .certificateChanged: ("The gateway's certificate has changed; polling has stopped", "error")
        }
    }
}

/// What the user has to do before polling can go on, over the map.
struct ConnectionNotice: View {
    @Environment(\.dsTheme) private var theme
    @Environment(\.openSettings) private var openSettings
    let model: AppModel

    var body: some View {
        switch model.monitor.connection {
        case .notConfigured:
            card(
                "Connect to your UniFi gateway",
                "Enter its address and an API key in Settings. You can also look around with an invented network."
            ) {
                Button("Open Settings…") { openSettings() }.keyboardShortcut(.defaultAction)
                Button("Open Sample Network") { model.setReplay(true) }
            }
        case .refused:
            card("The gateway refused the API key", "Nothing more is sent until you try again or enter another key.") {
                Button("Open Settings…") { openSettings() }.keyboardShortcut(.defaultAction)
                Button("Try Again") { model.monitor.retry() }
            }
        case .certificateUnapproved(let fingerprint):
            card("Is this your gateway?", """
            It presented this certificate (SHA-256). Approve it only while you are on your own network. \
            Your API key has not been sent.

            \(Self.grouped(fingerprint))
            """) {
                Button("Approve") { model.monitor.approveCertificate(fingerprint) }
            }
        case .certificateChanged(let fingerprint):
            card("The gateway's certificate has changed", """
            This happens after some UniFi updates, and also when something else answers at that address. \
            Your API key has not been sent.

            Now (SHA-256):
            \(Self.grouped(fingerprint))

            Approved before:
            \(Self.grouped(model.monitor.settings.approvedCertificate ?? ""))
            """) {
                Button("Approve the New Certificate") { model.monitor.approveCertificate(fingerprint) }
                Button("Try Again") { model.monitor.retry() }
            }
        case .connecting, .connected, .lost, .rateLimited: EmptyView()
        }
    }

    private func card(_ title: String, _ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: theme.space * 2) {
            Text(title).fontWeight(.semibold).foregroundStyle(theme.color("fg"))
            Text(text).foregroundStyle(theme.color("muted")).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack { buttons() }
        }
        .font(theme.mono())
        .padding(theme.space * 3)
        .frame(width: 520, alignment: .leading)
        .background(theme.color("raised"), in: RoundedRectangle(cornerRadius: theme.size("radius")))
        .overlay { RoundedRectangle(cornerRadius: theme.size("radius")).stroke(theme.color("border")) }
    }

    /// Groups of four, eight to a line, so two fingerprints can be compared by eye.
    private static func grouped(_ fingerprint: String) -> String {
        let groups = stride(from: 0, to: fingerprint.count, by: 4).map { String(fingerprint.dropFirst($0).prefix(4)) }
        return stride(from: 0, to: groups.count, by: 8).map { groups.dropFirst($0).prefix(8).joined(separator: " ") }
            .joined(separator: "\n")
    }
}
