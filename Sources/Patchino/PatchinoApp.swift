import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains(appManagementCheck) { exit(hasAppManagement() ? 0 : 1) }
        if CommandLine.arguments.contains(agentBridge) { exit(connectAgent()) }
        PatchinoApp.main()
    }
}

struct PatchinoApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage(SetupView.doneKey) private var setupIsDone = false

    var body: some Scene {
        MenuBarExtra { MenuBarPanel(delegate: delegate) } label: { MenuBarLabel(delegate: delegate) }
            .menuBarExtraStyle(.window)
        Window("Patchino", id: "main") {
            ZStack {
                // Not a sheet: macOS refuses to quit an app with an open sheet, and System Settings may want to restart Patchino here.
                if setupIsDone { AppList(model: delegate.model) } else { SetupView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            // Only take a place in the Dock while the window is open.
            .onAppear {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
                Task { await delegate.model.refresh() }
            }
            .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: 860, height: 720)
        .defaultLaunchBehavior(.suppressed)
        // Also for the keyboard and VoiceOver, which can't right-click the icon.
        .commands { CommandGroup(replacing: .appSettings) { Button("Permissions…") { delegate.showPermissions() }.keyboardShortcut(",") } }
    }
}

enum Filter: String, CaseIterable {
    case all = "All", updates = "Updates", selfUpdating = "Self-updating", unknown = "Unknown version", intelOnly = "Intel apps"

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .updates: "arrow.down.circle"
        case .selfUpdating: "arrow.clockwise"
        case .unknown: "questionmark.circle"
        case .intelOnly: "cpu"
        }
    }

    func includes(_ row: AppRow) -> Bool {
        switch self {
        case .all: true
        case .updates: row.order == .update
        case .selfUpdating: row.selfUpdating
        case .unknown: row.status == .failed || (row.status == .unknown && row.app.origin != .apple)
        case .intelOnly: row.app.isIntelOnly
        }
    }

    var help: String { self == .intelOnly ? "Made for Macs with an Intel processor. macOS 27 is the last version that runs these apps, apart from some old games." : "" }
}

struct AppList: View {
    let model: UpdateModel
    @State private var filter = Filter.all
    @State private var selection: AppRow.ID?
    @State private var removal: AppRow?
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $filter) {
                ForEach(Filter.allCases.filter { $0 != .intelOnly || $0 == filter || model.rows.contains(where: $0.includes) }, id: \.self) { filter in
                    Label(filter.rawValue, systemImage: filter.symbol).badge(model.rows.count(where: filter.includes)).help(filter.help)
                }
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(200)
        } detail: {
            detail
        }
    }

    private var detail: some View {
        ScrollViewReader { list in
            // The rows come later when a click on a notification starts Patchino.
            apps.task(id: model.rows.isEmpty ? nil : model.focus) {
                guard let id = model.focus, let row = model.rows.first(where: { $0.id == id }) else { return }
                filter = Filter.updates.includes(row) ? .updates : .all
                search = ""
                selection = id
                // The list has to show the filtered rows first, and guesses the height of rows it never drew, so one time ends up short.
                for _ in 1...4 {
                    try? await Task.sleep(for: .milliseconds(100))
                    list.scrollTo(id, anchor: .center)
                }
                model.focus = nil
            }
        }
    }

    private var apps: some View {
        let rows = model.rows.filter { filter.includes($0) && $0.matches(search) }.sorted(using: AppRow.sortOrder)
        let updates = rows.filter(Filter.updates.includes), others = rows.filter { !Filter.updates.includes($0) }
        return List(selection: $selection) {
            if updates.isEmpty || others.isEmpty {
                card(rows)
            } else {
                Section("Updates") { card(updates) }.listSectionSeparator(.hidden)
                Section("Other apps") { card(others) }.listSectionSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: AppRow.ID.self) { ids in
            if let row = model.rows.first(where: { $0.id == ids.first }) { SkipButton(row: row, model: model) }
            Button("Remove…", role: .destructive) { removal = removable(ids.first) }.disabled(removable(ids.first) == nil)
        }
        .onDeleteCommand { removal = removable(selection) }
        .confirmationDialog("Remove \(removal?.name ?? "")?", isPresented: Binding { removal != nil } set: { if !$0 { removal = nil } }, presenting: removal) { row in
            Button("Remove", role: .destructive) { Task { await model.remove(row) } }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(removalMessage(row))
        }
        .overlay {
            if model.isChecking && model.rows.isEmpty { ProgressView("Checking apps…") }
            else if rows.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .searchable(text: $search)
        .navigationSubtitle("\(model.statusText), \(model.rows.count) apps")
        .toolbar {
            ToolbarItemGroup {
                Button("Remove App", systemImage: "trash") { removal = removable(selection) }
                    .help("Remove the selected app")
                    .disabled(removable(selection) == nil)
                Button("Check Again", systemImage: "arrow.clockwise") { Task { await model.check() } }
                    .keyboardShortcut("r")
                    .disabled(model.isChecking || !model.installing.isEmpty)
            }
            if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
            ToolbarItem { UpdateAllButton(model: model) }
        }
    }

    /// The rows of one group, drawn as one rounded card.
    private func card(_ rows: [AppRow]) -> some View {
        ForEach(rows) { row in
            let top: CGFloat = row.id == rows.first?.id ? 14 : 0, bottom: CGFloat = row.id == rows.last?.id ? 14 : 0
            content(row)
                .listRowSeparator(top > 0 ? .hidden : .visible, edges: .top)
                .listRowSeparator(bottom > 0 ? .hidden : .visible, edges: .bottom)
                // The selected row keeps the highlight of macOS, which a background would cover.
                .listRowBackground(row.id == selection ? nil : UnevenRoundedRectangle(
                    topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
                    .fill(.quinary).padding(.horizontal, 10))
        }
    }

    private func content(_ row: AppRow) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: row.id)).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                AppName(row: row)
                VersionLine(row: row).font(.callout)
                if let error = model.errors[row.id] {
                    Text(error).font(.caption).foregroundStyle(.red).help(error)
                } else if row.isMajorUpdate {
                    Text("New major version: check your license").font(.caption).foregroundStyle(.orange)
                }
            }
            .lineLimit(1)
            Spacer()
            if row.selfUpdating { Image(systemName: "arrow.clockwise").foregroundStyle(.secondary).help("Updates itself").accessibilityLabel("Updates itself") }
            if row.isAutomatable, !row.selfUpdating || row.status == .update || model.updatesWhenIdle || model.isAutomatic(row) {
                Toggle("Let Patchino update \(row.name) automatically", isOn: automatic(row))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .help("Let Patchino update this app automatically, once a new version is three days old")
                    .frame(width: 40)
            } else {
                Color.clear.frame(width: 40, height: 1)
            }
            // Everything has the same width in every row, so it lines up.
            Group {
                if row.status == .update { UpdateButton(row: row, model: model) } else { Text(row.latest).font(.callout).foregroundStyle(.secondary).help(row.release?.source ?? "") }
            }
            .frame(width: 120, alignment: .trailing)
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width - 8 }
    }

    private func removable(_ id: AppRow.ID?) -> AppRow? {
        // macOS protects its own apps, and Patchino can't remove itself while it runs.
        model.rows.first { $0.id == id && $0.app.origin != .apple && !$0.app.isPatchino && !model.installing.contains($0.id) }
    }

    private func removalMessage(_ row: AppRow) -> String {
        let kept = "Your settings and documents are kept."
        if row.homebrewToken != nil { return "Homebrew deletes the app permanently; it does not go to the Trash. \(kept)" }
        if row.app.origin == .other, row.app.isOwnedByRoot {
            return "The app moves to the Trash; your password is needed. Background services may stay behind, so use the developer's own uninstaller if there is one. \(kept)"
        }
        return "The app moves to the Trash\(row.app.isOwnedByRoot ? "; your password is needed" : ""). \(kept)"
    }

    private func automatic(_ row: AppRow) -> Binding<Bool> {
        Binding { model.isAutomatic(row) } set: { isOn in
            model.setAutomatic(isOn, for: row)
            if isOn { Task { await Notifications.requestPermission() } }
        }
    }
}
