import Foundation
import Observation

@MainActor @Observable
final class UpdateModel {
    private(set) var rows: [AppRow] = []
    private(set) var isChecking = false
    private(set) var lastCheckFailed = false
    /// The last successful check.
    private(set) var lastCheck: Date?
    private let checkApps: @Sendable () async -> CheckResult
    private let installUpdate: @Sendable (AppRow) async throws -> Void
    /// Tells the user about new versions and about what a round of automatic updates did.
    @ObservationIgnored var notify: (Message) -> Void = { _ in }
    /// Patchino only restarts by itself when the user isn't looking at it.
    @ObservationIgnored var hasOpenWindow: () -> Bool = { false }
    /// Starts the version of Patchino that is on disk now, and quits this one.
    @ObservationIgnored var restart: () async throws -> Void = {}
    @ObservationIgnored private var needsRestart = false
    /// "app path|release" of failures already reported, because a failing update is tried again at every check.
    @ObservationIgnored private var reportedFailures: Set<String> = []
    private(set) var installing: Set<AppRow.ID> = []
    private(set) var errors: [AppRow.ID: String] = [:]
    /// Skips the updates that are still waiting.
    var isQuitting = false
    var automatic = Set(UserDefaults.standard.stringArray(forKey: "automatic") ?? []) {
        didSet { UserDefaults.standard.set(automatic.sorted(), forKey: "automatic") }
    }
    /// Not in the list above, because it is on by default and has to survive moving Patchino to another folder.
    private var updatesPatchino = UserDefaults.standard.object(forKey: "updatesPatchino") as? Bool ?? true {
        didSet { UserDefaults.standard.set(updatesPatchino, forKey: "updatesPatchino") }
    }
    /// App path -> "release|build" Patchino installed. Some vendors (Android Studio) never report the release number
    /// they publish, which would offer and download the same update every day.
    private var handled = UserDefaults.standard.dictionary(forKey: "handled") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(handled, forKey: "handled") }
    }

    var announcesNewVersions = UserDefaults.standard.bool(forKey: "announcesNewVersions") {
        didSet {
            UserDefaults.standard.set(announcesNewVersions, forKey: "announcesNewVersions")
            // What is already waiting isn't news.
            announced = nil
            if lastCheck != nil { _ = takeNewVersions() }
        }
    }
    /// App path -> newest version already reported. Nil until the first complete check, which only fills it.
    private var announced = UserDefaults.standard.dictionary(forKey: "announced") as? [String: String] {
        didSet { UserDefaults.standard.set(announced, forKey: "announced") }
    }
    /// "app path|CVE" of holes used in attacks that were already reported.
    private var reportedAttacks = Set(UserDefaults.standard.stringArray(forKey: "reportedAttacks") ?? []) {
        didSet { UserDefaults.standard.set(reportedAttacks.sorted(), forKey: "reportedAttacks") }
    }
    /// The app a clicked notification was about, until the list has shown it.
    var focus: AppRow.ID?

    init(checkApps: @escaping @Sendable () async -> CheckResult = checkInstalledApps, install: @escaping @Sendable (AppRow) async throws -> Void = install) {
        self.checkApps = checkApps
        installUpdate = install
    }

    var statusText: String {
        isChecking ? "Checking…" : lastCheckFailed ? "Could not check, will try again" : "\(updateCount) updates"
    }
    var updateCount: Int { rows.count { $0.status == .update } }
    private var unattendedUpdates: [AppRow] { rows.filter { $0.status == .update && $0.isAutomatable && !$0.isMajorUpdate } }
    /// Without Patchino itself, because its restart would wipe the results of the others.
    var bulkUpdates: [AppRow] { unattendedUpdates.filter { !$0.app.isPatchino } }
    /// Patchino itself comes last.
    private var automaticUpdates: [AppRow] { (bulkUpdates + unattendedUpdates.filter(\.app.isPatchino)).filter(isAutomatic) }

    func isAutomatic(_ row: AppRow) -> Bool { row.app.isPatchino ? updatesPatchino : automatic.contains(row.id) }

    func setAutomatic(_ isOn: Bool, for row: AppRow) {
        if row.app.isPatchino { updatesPatchino = isOn } else if isOn { automatic.insert(row.id) } else { automatic.remove(row.id) }
    }

    /// Looks often and does little, because one long timer would miss its moment on a sleeping or offline Mac.
    func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(10 * 60))
        }
    }

    /// Looks right away when something else changes an app, such as the App Store.
    func watch() async {
        for await _ in changes(in: InstalledApp.folders) {
            // A check that is still running may have read the old version.
            while isChecking || !installing.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            await refresh()
        }
    }

    /// Checks if that is due, then installs the automatic updates that can go ahead. Apps in use wait for a later round,
    /// failed updates for the next check.
    func refresh() async {
        let installed = await Task.detached { InstalledApp.scan() }.value
        takeOver(installed)
        let new = needsCheck(lastCheck: lastCheck, now: Date(), known: rows.map(\.app), installed: installed) ? await check() : []
        let due = automaticUpdates.filter { errors[$0.id] == nil && !isInUse($0.app) && !installing.contains($0.id) }
        await installAll(due)
        // Opened during the download: not a failure, wait for a later round.
        for row in due where isInUse(row.app) { errors[row.id] = nil }

        let updated = rows.filter { row in row.wasJustUpdated && due.contains { $0.id == row.id } }
        let failed = due.filter { errors[$0.id] != nil && reportedFailures.insert("\($0.id)|\($0.release?.version ?? "")").inserted }
        if var message = updateMessage(
            updated: updated.map { ($0.name, $0.installed) }, failed: failed.map { ($0.name, errors[$0.id] ?? "") }, new: new.map { ($0.name, $0.latest) }) {
            // The one the title starts with.
            message.app = (failed + updated + new).first?.id
            notify(message)
        }
        // After the automatic updates, because those may have closed the hole.
        let attacked = rows.filter { row in row.attacks.contains { !reportedAttacks.contains("\(row.id)|\($0)") } }
        if let message = attackMessage(attacked) {
            reportedAttacks.formUnion(attacked.flatMap { row in row.attacks.map { "\(row.id)|\($0)" } })
            notify(message)
        }
        if !hasOpenWindow() { await restartIfUpdated() }
    }

    /// Apps that something else updated. Their newest version is known, so this needs no check.
    func takeOver(_ installed: [InstalledApp]) {
        guard !isChecking else { return }
        for app in installed where !installing.contains(app.url.path) {
            guard let index = rows.firstIndex(where: { $0.id == app.url.path }) else { continue }
            let old = rows[index]
            // Another kind of app in the same place can have another source.
            guard (old.app.version, old.app.build) != (app.version, app.build), old.app.bundleID == app.bundleID, old.app.origin == app.origin,
                  let new = old.rescanned() else { continue }
            rows[index] = applyHandled(new)
            rows[index].wasJustUpdated = old.status == .update && rows[index].status == .current
            errors[old.id] = nil
        }
    }

    private func isInUse(_ app: InstalledApp) -> Bool { app.isPatchino ? hasOpenWindow() : app.isRunning }

    /// Returns the new versions to tell the user about. After a check by hand the list itself shows them.
    @discardableResult
    func check() async -> [AppRow] {
        guard !isChecking, installing.isEmpty else { return [] }
        isChecking = true
        let result = await checkApps()
        lastCheckFailed = !result.isComplete
        lastCheck = result.isComplete ? Date() : nil
        // Older versions say more than a list of errors.
        if result.isComplete || rows.isEmpty {
            rows = result.rows.map(applyHandled)
            errors = [:]
        }
        isChecking = false
        return result.isComplete ? takeNewVersions() : []
    }

    /// Every version comes out of this once. Only a newer one counts, because an unreachable source can make an older one show up for a while.
    private func takeNewVersions() -> [AppRow] {
        guard announcesNewVersions else { return [] }
        let new = rows.filter { row in
            row.status == .update && announced?[row.id].map { isUpdate(latest: row.release?.version ?? "", installed: $0, build: nil) == true } ?? true
        }
        let isFirst = announced == nil
        announced = (announced ?? [:]).merging(new.map { ($0.id, $0.release?.version ?? "") }) { $1 }
        // Automatic updates are reported once they are installed.
        let unattended = Set(automaticUpdates.map(\.id))
        return isFirst ? [] : new.filter { !unattended.contains($0.id) }
    }

    /// For updates the user asks for.
    func update(_ updates: [AppRow], mayQuit: Bool = false) async {
        await $mayQuitApps.withValue(mayQuit) { await installAll(updates) }
        if updates.contains(where: \.app.isPatchino) { await restartIfUpdated() }
    }

    private func restartIfUpdated() async {
        guard needsRestart, !isQuitting else { return }
        isQuitting = true
        do { try await restart() } catch {
            isQuitting = false
            errors[InstalledApp.ownPath] = error.localizedDescription
        }
    }

    private func installAll(_ updates: [AppRow]) async {
        let updates = updates.filter { !installing.contains($0.id) }
        installing.formUnion(updates.map(\.id))
        for row in updates {
            // Restarting ends every other update.
            while row.app.isPatchino, installing.count > 1 { try? await Task.sleep(for: .milliseconds(200)) }
            if !isQuitting { await update(row) }
            installing.remove(row.id)
        }
    }

    func remove(_ row: AppRow) async {
        guard installing.insert(row.id).inserted else { return }
        defer { installing.remove(row.id) }
        errors[row.id] = nil
        do {
            try await uninstall(row)
            rows.removeAll { $0.id == row.id }
            automatic.remove(row.id)
            handled[row.id] = nil
        } catch {
            errors[row.id] = error.localizedDescription
        }
    }

    private func update(_ row: AppRow) async {
        errors[row.id] = nil
        do {
            try await installUpdate(row)
            switch row.release?.route {
            case .appStore, .website, .openApp, nil: return  // finishes outside Patchino
            default: break
            }
            guard let new = row.rescanned(), new.app.version != row.app.version || new.app.build != row.app.build else {
                throw InstallError("The version did not change after updating")
            }
            handled[row.id] = handledKey(new)
            if row.app.isPatchino { needsRestart = true }
            if let index = rows.firstIndex(where: { $0.id == row.id }) {
                rows[index] = applyHandled(new)
                rows[index].wasJustUpdated = true
            }
        } catch {
            errors[row.id] = error.localizedDescription
        }
    }

    private func handledKey(_ row: AppRow) -> String { "\(row.release?.version ?? "")|\(row.app.build ?? "")" }

    private func applyHandled(_ row: AppRow) -> AppRow {
        var row = row
        if row.status == .update, handled[row.id] == handledKey(row) { row.status = .current }
        return row
    }
}

/// Twice a day by the clock, so time asleep counts, and as soon as an app was added, removed or changed.
func needsCheck(lastCheck: Date?, now: Date, known: [InstalledApp], installed: [InstalledApp]) -> Bool {
    guard let lastCheck, abs(now.timeIntervalSince(lastCheck)) < 12 * 60 * 60 else { return true }
    func versions(_ apps: [InstalledApp]) -> Set<String> { Set(apps.map { "\($0.url.path)|\($0.version ?? "")|\($0.build ?? "")" }) }
    return versions(known) != versions(installed)
}
