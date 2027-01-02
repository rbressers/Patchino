import CoreGraphics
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
    /// Nobody touched the keyboard or the mouse for five minutes.
    // shortcut: a film or a call also counts as idle, look at what keeps the screen on when updates get in the way of those
    @ObservationIgnored var isIdle: () -> Bool = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) >= 5 * 60
    }
    /// "app path|release" of failures already reported, because a failing update is tried again at every check.
    @ObservationIgnored private var reportedFailures: Set<String> = []
    private(set) var installing: Set<AppRow.ID> = []
    private(set) var errors: [AppRow.ID: String] = [:]
    /// Skips the updates that are still waiting.
    var isQuitting = false
    var automatic = Set(UserDefaults.standard.stringArray(forKey: "automatic") ?? []) {
        didSet { UserDefaults.standard.set(automatic.sorted(), forKey: "automatic") }
    }
    /// Makes every app automatic, but only while nobody uses the Mac.
    var updatesWhenIdle = UserDefaults.standard.bool(forKey: "updatesWhenIdle") {
        didSet { UserDefaults.standard.set(updatesWhenIdle, forKey: "updatesWhenIdle") }
    }
    /// The apps the user switched off, which stay off when every app is automatic.
    private(set) var manual = Set(UserDefaults.standard.stringArray(forKey: "manual") ?? []) {
        didSet { UserDefaults.standard.set(manual.sorted(), forKey: "manual") }
    }
    /// Not in the lists above, because it is on by default and has to survive moving Patchino to another folder.
    private var updatesPatchino = UserDefaults.standard.object(forKey: "updatesPatchino") as? Bool ?? true {
        didSet { UserDefaults.standard.set(updatesPatchino, forKey: "updatesPatchino") }
    }
    /// App path -> "release|build" Patchino installed. Some vendors (Android Studio) never report the release number
    /// they publish, which would offer and download the same update every day.
    private var handled = UserDefaults.standard.dictionary(forKey: "handled") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(handled, forKey: "handled") }
    }

    /// App path -> the version the user doesn't want.
    private(set) var skipped = UserDefaults.standard.dictionary(forKey: "skipped") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(skipped, forKey: "skipped") }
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
    /// App path -> since when an automatic update waits for the user to quit the app. Distant future once the user was told.
    var waiting = UserDefaults.standard.dictionary(forKey: "waiting") as? [String: Date] ?? [:] {
        didSet { UserDefaults.standard.set(waiting, forKey: "waiting") }
    }

    /// "app path|CVE" of holes used in attacks that were already reported.
    private var reportedAttacks = Set(UserDefaults.standard.stringArray(forKey: "reportedAttacks") ?? []) {
        didSet { UserDefaults.standard.set(reportedAttacks.sorted(), forKey: "reportedAttacks") }
    }
    /// App path -> the versions Patchino has seen since the app fell behind, and when it first saw them.
    var firstSeen = UserDefaults.standard.dictionary(forKey: "firstSeen") as? [String: [String: Date]] ?? [:] {
        didSet { UserDefaults.standard.set(firstSeen, forKey: "firstSeen") }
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

    /// For the menu bar. With every app automatic, only the updates that need the user, also because they failed.
    var badgeCount: Int { updatesWhenIdle ? updateCount - automaticUpdates.count { errors[$0.id] == nil } : updateCount }

    /// The automatic updates that can go ahead now.
    private var dueUpdates: [AppRow] {
        // A check that is still running can find a newer version, and waiting for another update can take until the user is back.
        guard !isChecking, installing.isEmpty, !updatesWhenIdle || isIdle() else { return [] }
        return automaticUpdates.filter { isSettled($0) && errors[$0.id] == nil && !isInUse($0.app) }
    }

    func isAutomatic(_ row: AppRow) -> Bool {
        row.app.isPatchino ? updatesPatchino : updatesWhenIdle ? row.isAutomatable && !manual.contains(row.id) : automatic.contains(row.id)
    }

    func setAutomatic(_ isOn: Bool, for row: AppRow) {
        if row.app.isPatchino { updatesPatchino = isOn }
        else if isOn { automatic.insert(row.id); manual.remove(row.id) }
        else { automatic.remove(row.id); manual.insert(row.id) }
    }

    /// Looks often and does little, because one long timer would miss its moment on a sleeping or offline Mac.
    func run() async {
        while !Task.isCancelled {
            await refresh()
            let next = ContinuousClock.now + .seconds(10 * 60)
            // Looks for a moment without anyone every minute, because many Macs go to sleep soon after that.
            repeat { try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10)) }
            while !Task.isCancelled && .now < next && (!updatesWhenIdle || dueUpdates.isEmpty)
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
        // Another round is busy, and tells about it when it is done.
        guard !isChecking, installing.isEmpty else { return }
        let new = needsCheck(lastCheck: lastCheck, now: Date(), known: rows.map(\.app), installed: installed) ? await check() : []
        var due: [AppRow] = [], seen: Set<AppRow.ID> = []
        // One by one: meanwhile the user can come back, skip a version or turn a switch off, and an app can update itself.
        while let next = dueUpdates.first(where: { !seen.contains($0.id) }) {
            seen.insert(next.id)
            guard let app = InstalledApp(url: next.app.url), app.bundleID == next.app.bundleID, app.origin == next.app.origin else { continue }
            takeOver([app])
            guard let row = dueUpdates.first(where: { $0.id == next.id }) else { continue }
            due.append(row)
            await installAll([row])
            // Comes last, because it restarts.
            if row.app.isPatchino { break }
        }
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
        if let message = waitingMessage(takeWaiting()) { notify(message) }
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
            rows[index] = applyChoices(new)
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
            rows = result.rows.map(applyChoices)
            errors = [:]
            noteVersions()
        }
        isChecking = false
        return result.isComplete ? takeNewVersions() : []
    }

    /// An app whose source is unreachable for a while keeps its dates.
    private func noteVersions() {
        var seen = firstSeen.filter { id, _ in rows.contains { $0.id == id && $0.status != .current } }
        for row in rows where row.status == .update {
            let version = row.release?.version ?? ""
            seen[row.id, default: [:]][version] = seen[row.id]?[version] ?? Date()
        }
        firstSeen = seen
    }

    /// A version that is broken, or that doesn't really come from its developer, is often found out within days.
    private func isSettled(_ row: AppRow) -> Bool {
        row.safety == .hole || Patchino.isSettled(row.release?.version ?? "", seen: firstSeen[row.id] ?? [:], now: Date())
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

    /// Apps that were open at every round for three days. Each comes out of this once, until it is updated.
    private func takeWaiting() -> [AppRow] {
        // Without a complete check, the list has no updates.
        guard lastCheck != nil else { return [] }
        let open = automaticUpdates.filter { isSettled($0) && !$0.app.isPatchino && isInUse($0.app) }
        let since = open.map { ($0.id, waiting[$0.id] ?? Date()) }
        let late = Set(since.filter { $0.1.timeIntervalSinceNow <= -3 * 24 * 60 * 60 }.map(\.0))
        waiting = Dictionary(uniqueKeysWithValues: since.map { ($0.0, late.contains($0.0) ? .distantFuture : $0.1) })
        return open.filter { late.contains($0.id) }
    }

    /// For the button in a notification, which shows nothing by itself.
    func updateWaiting(_ ids: [AppRow.ID]) async {
        // The click may have started Patchino.
        while isChecking || (lastCheck == nil && !lastCheckFailed) { try? await Task.sleep(for: .milliseconds(200)) }
        let updates = rows.filter { ids.contains($0.id) && $0.status == .update }
        await update(updates, mayQuit: true)
        let results = rows.filter { row in updates.contains { $0.id == row.id } }
        if var message = updateMessage(
            updated: results.filter(\.wasJustUpdated).map { ($0.name, $0.installed) },
            failed: results.compactMap { row in errors[row.id].map { (row.name, $0) } }, new: []) {
            message.app = results.first { errors[$0.id] != nil }?.id ?? results.first?.id
            notify(message)
        }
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
        // A Mac that goes to sleep breaks off the download.
        let activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Updating apps")
        defer { ProcessInfo.processInfo.endActivity(activity) }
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
            manual.remove(row.id)
            handled[row.id] = nil
            skipped[row.id] = nil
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
                rows[index] = applyChoices(new)
                rows[index].wasJustUpdated = true
            }
        } catch {
            errors[row.id] = error.localizedDescription
        }
    }

    private func handledKey(_ row: AppRow) -> String { "\(row.release?.version ?? "")|\(row.app.build ?? "")" }

    /// Takes away the updates that Patchino already installed and those the user skipped.
    private func applyChoices(_ row: AppRow) -> AppRow {
        var row = row
        if row.status == .update, handled[row.id] == handledKey(row) { row.status = .current }
        if row.status == .update, let version = skipped[row.id], row.isSkipped(version) { row.status = .skipped }
        return row
    }

    func setSkipped(_ isSkipped: Bool, for row: AppRow) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }), [.update, .skipped].contains(rows[index].status), !installing.contains(row.id) else { return }
        skipped[row.id] = isSkipped ? rows[index].release?.version : nil
        rows[index].status = isSkipped ? .skipped : .update
        errors[row.id] = nil
    }
}

/// Three days old. Or the app has been behind for a week, because one with a new version every day would never be updated.
func isSettled(_ version: String, seen: [String: Date], now: Date) -> Bool {
    guard let first = seen[version], let behind = seen.values.min() else { return false }
    let day = 24 * 60 * 60.0
    return now.timeIntervalSince(first) >= 3 * day || now.timeIntervalSince(behind) >= 7 * day
}

/// Twice a day by the clock, so time asleep counts, and as soon as an app was added, removed or changed.
func needsCheck(lastCheck: Date?, now: Date, known: [InstalledApp], installed: [InstalledApp]) -> Bool {
    guard let lastCheck, abs(now.timeIntervalSince(lastCheck)) < 12 * 60 * 60 else { return true }
    func versions(_ apps: [InstalledApp]) -> Set<String> { Set(apps.map { "\($0.url.path)|\($0.version ?? "")|\($0.build ?? "")" }) }
    return versions(known) != versions(installed)
}
