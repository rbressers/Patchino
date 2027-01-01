import UserNotifications

struct Message: Equatable {
    let title: String
    let body: String
    /// Shown when the user clicks the notification.
    var app: AppRow.ID?
    /// Updated by the button in the notification, which is only there with such apps.
    var updates: [AppRow.ID] = []
}

/// One message for everything a check brought up, nil when there is nothing to tell. The title is about what matters most.
func updateMessage(updated: [(name: String, version: String)], failed: [(name: String, reason: String)], new: [(name: String, version: String)]) -> Message? {
    func versions(_ apps: [(name: String, version: String)]) -> String { apps.map { "\($0.name) \($0.version)" }.joined(separator: ", ") }

    var body = failed.map { "\($0.name): \($0.reason)" }
    if !updated.isEmpty { body.append((failed.isEmpty ? "" : "Updated: ") + versions(updated)) }
    if !new.isEmpty { body.append((body.isEmpty ? "" : "New: ") + versions(new)) }
    let title = if !failed.isEmpty { "\(subject(failed.map(\.name))) could not be updated" }
        else if !updated.isEmpty { "\(subject(updated.map(\.name))) \(updated.count == 1 ? "was" : "were") updated" }
        else if new.count > 3 { "\(new.count) new versions" }
        else { "New version\(new.count == 1 ? "" : "s") of \(subject(new.map(\.name)))" }
    return body.isEmpty ? nil : Message(title: title, body: body.joined(separator: "\n"))
}

private func subject(_ names: [String]) -> String {
    names.count > 3 ? "\(names.count) apps" : names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
}

/// About automatic updates that wait for an app to be quit.
func waitingMessage(_ rows: [AppRow]) -> Message? {
    guard let first = rows.first else { return nil }
    return Message(
        title: "\(subject(rows.map(\.name))) can't be updated while \(rows.count == 1 ? "it is" : "they are") open",
        body: rows.map { "\($0.name) \($0.latest)" }.joined(separator: ", "), app: first.id, updates: rows.map(\.id))
}

/// About apps with a security hole that is used in attacks.
func attackMessage(_ rows: [AppRow]) -> Message? {
    guard let first = rows.first else { return nil }
    let advice = rows.map { row in
        if row.app.origin == .apple { return "\(row.name): update macOS" }
        // Also when the user skipped the update, because now there is a reason to take it.
        let isFixed = [.update, .skipped].contains(row.status) && row.holes?.attacks(on: row.release?.version ?? "", build: nil).isEmpty == true
        return isFixed ? "\(row.name): update to \(row.newest)" : "\(row.name): no update yet"
    }
    let holes = rows.count == 1 ? "A security hole in \(first.name) is" : "Security holes in \(subject(rows.map(\.name))) are"
    return Message(title: "\(holes) used in attacks", body: advice.joined(separator: "\n"), app: first.id)
}

@MainActor
enum Notifications {
    nonisolated static let update = "update"

    static func addButtons() {
        let button = UNNotificationAction(identifier: update, title: "Restart and Update")
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: update, actions: [button], intentIdentifiers: [])])
    }

    /// macOS only shows its question the first time.
    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: .alert)) ?? false
    }

    static func post(_ message: Message) async {
        await requestPermission()
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        if let app = message.app { content.userInfo = ["app": app, "updates": message.updates] }
        if !message.updates.isEmpty { content.categoryIdentifier = update }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// macOS hides banners of the active app by default, and automatic updates often start right after the window opens.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let app = info["app"] as? String, updates = info["updates"] as? [String] ?? [], isButton = response.actionIdentifier == Notifications.update
        await MainActor.run {
            if isButton { Task { await model.updateWaiting(updates) }; return }
            model.focus = app
            openMainWindow()
        }
    }
}
