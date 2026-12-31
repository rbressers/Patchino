import ServiceManagement
import SwiftUI
import UserNotifications

/// Helps with what macOS wants the user to allow. Opens at the first start, and later from the menu of the icon in the menu bar.
struct SetupView: View {
    static let doneKey = "setupDone"

    @AppStorage(Self.doneKey) private var isDone = false
    @State private var askedAppManagement = false
    @State private var notifications = UNAuthorizationStatus.notDetermined
    @State private var managesApps = false
    @State private var opensAtLogin = LoginItem.isOn
    @State private var loginError: String?

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                Text("Set up Patchino").font(.title2.bold())
                Text("macOS wants you to allow a few things first. You can skip any of them and turn them on later.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 0) {
                PermissionRow(
                    symbol: "bell.badge", title: "Notifications",
                    reason: "Tells you what was updated automatically, or why that failed.",
                    hint: notifications == .denied ? "Turn on “Allow notifications” for Patchino in System Settings." : nil,
                    isOn: notifications == .authorized, button: notifications == .denied ? "Open Settings" : "Allow", action: allowNotifications)
                if Homebrew.hasApps {
                    Divider()
                    PermissionRow(
                        symbol: "shippingbox", title: "App Management",
                        reason: "Lets Homebrew update an app in place, so it keeps its spot in the Dock and its notification settings.",
                        hint: askedAppManagement ? "Turn on Patchino in the list. Restarting it isn't needed." : nil,
                        isOn: managesApps, button: "Open Settings", action: allowAppManagement)
                }
                Divider()
                PermissionRow(
                    symbol: "power", title: "Open at login",
                    reason: "Keeps automatic updates going after you restart your Mac.",
                    hint: loginError, isOn: opensAtLogin, button: "Turn On", action: openAtLogin)
            }
            .background(.quinary, in: .rect(cornerRadius: 14))
            Text("To check for new versions, Patchino asks Apple about your App Store apps, in the store of your region. It asks GitHub about apps it can't find anywhere else. They see which apps you ask about, but not your name.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Done") { isDone = true }.keyboardShortcut(.defaultAction).controlSize(.large)
        }
        .padding(24)
        .frame(width: 480)
        // The switches are in System Settings, which doesn't tell when they change.
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        opensAtLogin = LoginItem.isOn
        if !managesApps { managesApps = await canModifyApps() }
    }

    private func allowNotifications() {
        if notifications == .denied {
            openSettings("com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
        } else {
            Task { await Notifications.requestPermission() }
        }
    }

    private func allowAppManagement() {
        askedAppManagement = true
        Task {
            await joinAppManagementList()
            openSettings("com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles")
        }
    }

    private func openAtLogin() {
        do { try LoginItem.set(true); loginError = nil } catch { loginError = error.localizedDescription }
        opensAtLogin = LoginItem.isOn
    }

    private func openSettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:\(page)") { NSWorkspace.shared.open(url) }
    }
}

private struct PermissionRow: View {
    let symbol: String, title: String, reason: String, hint: String?, isOn: Bool, button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(reason).font(.callout).foregroundStyle(.secondary)
                if let hint, !isOn { Text(hint).font(.callout).foregroundStyle(.orange) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if isOn {
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("\(title) is on")
            } else {
                Button(button, action: action).accessibilityLabel("\(title): \(button)")
            }
        }
        .padding(12)
    }
}

@MainActor
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ isOn: Bool) throws {
        defer { if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() } }
        if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

/// macOS keeps repeating its first answer to a running app, so a switch that was just turned on would go unnoticed. A new process gets the current one.
func canModifyApps() async -> Bool {
    guard let patchino = Bundle.main.executablePath else { return false }
    return (try? await run(patchino, [appManagementCheck])) != nil
}

let appManagementCheck = "--check-app-management"

/// There is no public way to ask this. Full Disk Access includes App Management.
func hasAppManagement() -> Bool {
    guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY), let symbol = dlsym(tcc, "TCCAccessPreflight") else { return false }
    let preflight = unsafeBitCast(symbol, to: (@convention(c) (CFString, CFDictionary?) -> Int32).self)
    return ["kTCCServiceSystemPolicyAppBundles", "kTCCServiceSystemPolicyAllFiles"].contains { preflight($0 as CFString, nil) == 0 }
}

/// macOS lists Patchino in System Settings, and warns the user, once it tried to change a protected app. Only apps that were opened before are protected.
func joinAppManagementList() async {
    _ = InstalledApp.scan().contains { !$0.isOwnedByRoot && isProtected($0.url) }
}

/// Opens a file for writing and closes it again, which changes nothing.
func isProtected(_ app: URL) -> Bool {
    let file = open(app.appending(path: "Contents/Info.plist").path, O_WRONLY)
    guard file < 0 else { close(file); return false }
    return errno == EPERM
}
