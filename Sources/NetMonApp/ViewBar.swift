import DevStyleKit
import NetMonCore
import SwiftUI

/// The View menu's commands, always in reach at the top of the window.
struct ViewBar: View {
    @Environment(\.dsTheme) private var theme
    @State private var isTidyingAll = false
    let model: AppModel

    var body: some View {
        // a narrow window gets the panes as a menu
        ViewThatFits(in: .horizontal) {
            bar(isCompact: false)
            bar(isCompact: true)
        }
        .font(theme.mono(0.8))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.color("panel"))
        .alert("Tidy everything?", isPresented: $isTidyingAll) {
            Button("Tidy Everything") { model.tidy(movesPlaced: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also moves what you placed by hand (\(model.placedCount)), and can't be undone.")
        }
    }

    private func bar(isCompact: Bool) -> some View {
        HStack(spacing: theme.space) {
            button("−", "Zoom out") { model.zoom(by: 0.8) }
            button("+", "Zoom in") { model.zoom(by: 1.25) }
            button("Fit", "Fit the map to the window") { model.fit() }
            button("Tidy", "Rearrange the map, except what you placed by hand") { model.tidy() }
            button("Tidy All…", "Rearrange the map, including what you placed by hand") { isTidyingAll = true }
                .disabled(model.placedCount == 0)
            separator
            toggle("Hide Offline", isOn: Binding(get: { model.hidesOffline }, set: { model.hidesOffline = $0 }))
            separator
            Text("Switch or AP shows").foregroundStyle(theme.color("muted"))
            Picker("Switch or AP shows", selection: Binding(get: { model.hubReach }, set: { model.hubReach = $0 })) {
                ForEach(HubReach.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("What choosing a switch or access point shows")
            separator
            if isCompact {
                Menu("Panes") { PaneToggles(model: model) }
            } else {
                ForEach(Pane.allCases, id: \.self) { pane in
                    toggle(pane.title, isOn: Binding(get: { model.shows(pane) }, set: { model.setShows(pane, $0) }))
                }
            }
            Menu("Style") { DSStyleProfileMenu(store: model.style).pickerStyle(.inline) }
        }
        .fixedSize()
    }

    private var separator: some View { theme.color("border").frame(width: 1, height: 14) }

    private func button(_ title: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).help(help).accessibilityLabel(help)
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn).toggleStyle(.button)
    }
}
