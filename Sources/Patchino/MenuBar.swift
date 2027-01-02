import SwiftUI
import UserNotifications

/// Starts Patchino without opening its window.
let inMenuBar = "--in-menu-bar"

/// Owns the model, so checks and updates go on while no window is open.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = UpdateModel()
    let agents = AgentConnection()
    private(set) var staysInMenuBar = false
    /// Set by the menu bar label, since only views can open a window.
    var openMainWindow: () -> Void = {}

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        staysInMenuBar = launchedAtLogin || CommandLine.arguments.contains(inMenuBar)
        UNUserNotificationCenter.current().delegate = self
        Notifications.addButtons()
        model.notify = { message in Task { await Notifications.post(message) } }
        // The first part also counts a minimized window, the second one the menu bar panel.
        model.hasOpenWindow = { NSApp.activationPolicy() == .regular || NSApp.windows.contains { $0.isVisible && $0.canBecomeKey } }
        model.restart = restart
        addIconMenu()
        agents.update(AgentServer(model: model))
        Task { await model.run() }
        Task { await model.watch() }
    }

    func showPermissions() {
        UserDefaults.standard.set(false, forKey: SetupView.doneKey)
        openMainWindow()
    }

    /// MenuBarExtra has no menu for a right-click, so this catches the click before the panel opens.
    private func addIconMenu() {
        NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self, event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let icon = event.window?.contentView?.firstStatusBarButton else { return event }
            let menu = NSMenu()
            menu.addItem(withTitle: "Permissions…", action: #selector(permissionsChosen), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Patchino", action: #selector(NSApplication.terminate), keyEquivalent: "")
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: icon.isFlipped ? icon.bounds.maxY + 6 : -6), in: icon)
            return nil
        }
    }

    @objc private func permissionsChosen() { showPermissions() }

    /// Quits only once the new version runs, so there is always one left.
    private func restart() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        if NSApp.activationPolicy() != .regular {
            configuration.arguments = [inMenuBar]
            configuration.activates = false
        }
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quitting halfway through a replacement would leave the app in the Trash, so finish the current one first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.installing.isEmpty else { return .terminateNow }
        model.isQuitting = true
        Task {
            while !model.installing.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private extension NSView {
    var firstStatusBarButton: NSStatusBarButton? {
        self as? NSStatusBarButton ?? subviews.lazy.compactMap(\.firstStatusBarButton).first
    }
}

struct MenuBarLabel: View {
    private static let icon: NSImage = {
        let image = Bundle.main.image(forResource: "MenuBarIcon") ?? NSImage()
        image.isTemplate = true
        return image
    }()

    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let count = delegate.model.badgeCount
        Label { Text(count == 0 ? "" : "\(count)") } icon: { Image(nsImage: Self.icon) }
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Patchino, \(count) updates")
            // The label is the only view that exists at launch.
            .task {
                delegate.openMainWindow = {
                    openWindow(id: "main")
                    // A window that was already open stays behind other apps otherwise.
                    NSApp.activate()
                }
                if !delegate.staysInMenuBar { delegate.openMainWindow() }
            }
    }
}

struct MenuBarPanel: View {
    let delegate: AppDelegate
    private var model: UpdateModel { delegate.model }
    @State private var opensAtLogin = LoginItem.isOn
    @State private var loginError: String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AgentConnection.isOnKey) private var allowsAgents = false

    var body: some View {
        let rows = model.rows.filter(Filter.updates.includes).sorted(using: AppRow.sortOrder)
        VStack(spacing: 10) {
            HStack {
                Text(model.statusText).font(.headline)
                Spacer()
                UpdateAllButton(model: model)
            }
            .padding(.leading, 6)
            if rows.isEmpty {
                Text(model.isChecking ? "Checking apps…" : model.lastCheckFailed ? "No connection to the app catalog" : "Everything is up to date").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) {
                            if $0.id != rows.first?.id { Divider().padding(.horizontal, 12) }
                            row($0)
                        }
                    }
                }
                .frame(height: min(CGFloat(rows.count) * 47 - 1, 330))
                .background(.quinary, in: .rect(cornerRadius: 14))
                .clipShape(.rect(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 8) {
                setting("Update all apps automatically", isOn: Binding { model.updatesWhenIdle } set: { setUpdatesWhenIdle($0) })
                Text("While you are not using your Mac, once a version is three days old. Open apps are left alone.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                setting("Notify about new versions", isOn: Binding { model.announcesNewVersions } set: { setAnnouncesNewVersions($0) })
                Divider()
                setting("Open at login", isOn: Binding { opensAtLogin } set: { setOpensAtLogin($0) })
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Divider()
                setting("Let AI agents use Patchino", isOn: $allowsAgents)
                    .onChange(of: allowsAgents) { delegate.agents.update(AgentServer(model: model)) }
                Text("They can start updates. They see all your apps with their known security holes, and so does the company behind the agent.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 9).padding(.horizontal, 12)
            .background(.quinary, in: .rect(cornerRadius: 14))
            // macOS only closes the panel after a click outside it.
            Button { dismiss(); delegate.openMainWindow() } label: { Text("Show All Apps").frame(maxWidth: .infinity) }
                .controlSize(.large).buttonBorderShape(.capsule)
        }
        .padding(12)
        .frame(width: 340)
        .onAppear {
            opensAtLogin = LoginItem.isOn
            Task { await model.refresh() }
        }
    }

    private func setting(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
    }

    private func row(_ row: AppRow) -> some View {
        HStack {
            Image(nsImage: NSWorkspace.shared.icon(forFile: row.id)).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading) {
                AppName(row: row)
                if let error = model.errors[row.id] {
                    Text(error).font(.caption).foregroundStyle(.red).help(error)
                } else {
                    VersionLine(row: row).font(.caption)
                }
            }
            .lineLimit(1)
            Spacer()
            UpdateButton(row: row, model: model)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .contentShape(.rect)
        .contextMenu { SkipButton(row: row, model: model) }
    }

    private func setUpdatesWhenIdle(_ isOn: Bool) {
        model.updatesWhenIdle = isOn
        if isOn { Task { await Notifications.requestPermission() } }
    }

    private func setAnnouncesNewVersions(_ isOn: Bool) {
        model.announcesNewVersions = isOn
        // macOS asks only once. After a refusal, the permissions page leads to the right settings.
        if isOn { Task { if await !Notifications.requestPermission() { dismiss(); delegate.showPermissions() } } }
    }

    private func setOpensAtLogin(_ isOn: Bool) {
        do { try LoginItem.set(isOn); loginError = nil } catch { loginError = error.localizedDescription }
        opensAtLogin = LoginItem.isOn
    }
}

/// Opens the page of the app. Only looks like a link under the pointer, to keep the list quiet.
struct AppName: View {
    let row: AppRow
    @Environment(\.openURL) private var openURL
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let page = row.page {
                Button { openURL(page) } label: { Text(row.name).fontWeight(.medium).underline(isHovered) }
                    .buttonStyle(.plain).pointerStyle(.link).onHover { isHovered = $0 }
                    .accessibilityRemoveTraits(.isButton).accessibilityAddTraits(.isLink)
            } else {
                Text(row.name).fontWeight(.medium)
            }
            if row.app.isIntelOnly {
                Text("Intel").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: .capsule).fixedSize()
                    .help(Filter.intelOnly.help)
            }
        }
    }
}

struct VersionLine: View {
    let row: AppRow
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        HStack(spacing: 4) {
            SafetyShield(safety: row.safety)
            Group {
                if row.wasJustUpdated {
                    Text("Updated to \(row.installed)").foregroundStyle(.green)
                } else if row.status == .update {
                    HStack(spacing: 0) {
                        Text("\(row.installed) → ")
                        NewVersion(row: row).fontWeight(.semibold).foregroundStyle(latest)
                    }
                    .help(row.release?.source ?? "")
                } else {
                    Text(row.installed)
                }
            }
            .monospacedDigit().foregroundStyle(.secondary)
        }
    }

    /// The accent color can't be read on a selected row, which has the same color.
    private var latest: AnyShapeStyle { prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint) }
}

/// Shows what is new. Only looks like a link under the pointer, as the name of an app.
struct NewVersion: View {
    let row: AppRow
    @State private var isHovered = false
    @State private var showsNotes = false

    var body: some View {
        if let notes = row.release?.notes.map(readableNotes), !notes.characters.isEmpty {
            Button { showsNotes = true } label: { Text(row.latest).underline(isHovered) }
                .buttonStyle(.plain).pointerStyle(.link).onHover { isHovered = $0 }
                .accessibilityLabel("What's new in \(row.latest)")
                .popover(isPresented: $showsNotes, arrowEdge: .bottom) { ReleaseNotes(row: row, notes: notes) }
        } else {
            Text(row.latest)
        }
    }
}

struct ReleaseNotes: View {
    let row: AppRow
    let notes: AttributedString

    var body: some View {
        let text = Text(notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: 10) {
            Text("\(row.name) \(row.latest)").font(.headline)
            // As high as the text, up to a limit.
            ViewThatFits(in: .vertical) { text; ScrollView { text } }
            if let page = row.page { Link("Open Page", destination: page) }
        }
        .padding(16)
        .frame(width: 380)
        .frame(maxHeight: 400)
    }
}

struct SafetyShield: View {
    let safety: Safety

    var body: some View {
        // Also different shapes, for people who can't tell the colors apart.
        let (icon, color, meaning): (String, Color, String) = switch safety {
        case .hole: ("exclamationmark.shield.fill", .red, "Has a known security hole")
        case .noKnownHole: ("checkmark.shield.fill", .green, "No known security holes")
        case .unknown: ("shield.fill", .gray, "Unknown if it has security holes")
        }
        Image(systemName: icon).foregroundStyle(color).help(meaning).accessibilityLabel(meaning)
    }
}

/// In the menu of an app that has an update.
struct SkipButton: View {
    let row: AppRow
    let model: UpdateModel

    var body: some View {
        if row.status == .update {
            let major = row.isMajorUpdate ? Version(row.newest)?.numbers.first : nil
            Button("Skip Version \(major.map(String.init) ?? row.newest)") { model.setSkipped(true, for: row) }
        } else if row.status == .skipped {
            Button("Stop Skipping \(row.newest)") { model.setSkipped(false, for: row) }
        }
    }
}

struct UpdateAllButton: View {
    let model: UpdateModel

    var body: some View {
        Button("Update All (\(model.bulkUpdates.count))") { Task { await model.update(model.bulkUpdates) } }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .help("Skips new major versions, App Store apps, updates that need a password and Patchino itself")
            .disabled(model.isChecking || !model.installing.isEmpty || model.bulkUpdates.isEmpty)
    }
}

struct UpdateButton: View {
    let row: AppRow
    let model: UpdateModel

    var body: some View {
        if model.installing.contains(row.id) {
            ProgressView().controlSize(.small).accessibilityLabel("Updating \(row.name)")
        } else if row.status == .update, let route = row.release?.route {
            Button(label(route)) { Task { await model.update([row], mayQuit: true) } }.buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityLabel("\(row.name): \(label(route))")
                .help(row.app.isPatchino ? "Patchino restarts to update itself" : "")
        }
    }

    private func label(_ route: Route) -> String {
        switch route {
        case .appStore: "App Store"
        case .website: "Website"
        case .openApp: "Open"
        default: "Update"
        }
    }
}
