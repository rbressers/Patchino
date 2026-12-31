import AppKit
import CryptoKit
import Security

struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Homebrew {
    static let prefix = ["/opt/homebrew", "/usr/local"].first { FileManager.default.isExecutableFile(atPath: "\($0)/bin/brew") }

    static var hasApps: Bool {
        prefix.flatMap { try? FileManager.default.contentsOfDirectory(at: URL(filePath: "\($0)/Caskroom"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles) }?.isEmpty == false
    }

    static func manages(_ token: String) -> Bool {
        prefix.map { FileManager.default.fileExists(atPath: "\($0)/Caskroom/\(token)") } ?? false
    }
}

private let microsoftUpdater = "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app/Contents/MacOS/msupdate"

/// App path -> the id Microsoft AutoUpdate registered for it.
func microsoftUpdateIDs() -> [String: String] {
    guard FileManager.default.isExecutableFile(atPath: microsoftUpdater) else { return [:] }
    let apps = UserDefaults(suiteName: "com.microsoft.autoupdate2")?.dictionary(forKey: "Applications") ?? [:]
    return apps.compactMapValues { ($0 as? [String: Any])?["Application ID"] as? String }
}

func install(_ row: AppRow) async throws {
    let app = row.app
    switch row.release?.route {
    case .homebrew(let token, _):
        try await whileNotRunning(app) { try await brew("upgrade", token) }
    case .microsoft(let id):
        try await whileNotRunning(app) { try await run(microsoftUpdater, ["--install", "--apps", id]) }
    case .download(let url, let sha256, _):
        try await replace(app, from: url, sha256: sha256)
    case .appStore(let page), .website(let page):
        NSWorkspace.shared.open(page)
    case .openApp:
        NSWorkspace.shared.open(app.url)
    case nil:
        break
    }
}

/// Moves the app to the Trash. Homebrew deletes its own apps, otherwise it would keep listing them as installed.
func uninstall(_ row: AppRow) async throws {
    try requireNotRunning(row.app)
    if let token = row.homebrewToken {
        try await brew("uninstall", token)
    } else if row.app.isOwnedByRoot {
        try await runAsAdministrator(inPrivateFolder(uninstallCommand(row.app.url, trash: trashLocation(for: row.app))))
    } else {
        try moveToTrash(row.app.url)
    }
}

extension InstalledApp {
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
}

private func requireNotRunning(_ app: InstalledApp) throws {
    guard !app.isRunning else { throw InstallError("Quit \(app.name) first") }
}

/// Set for an update of one app that the user asked for. The others leave an open app alone.
@TaskLocal var mayQuitApps = false

/// Quits an open app if that is allowed, and opens it again afterwards, also when the work failed. Patchino keeps running.
func whileNotRunning(_ app: InstalledApp, timeout: Duration = .seconds(60), _ work: () async throws -> Void) async throws {
    guard !app.isPatchino, app.isRunning else { return try await work() }
    if mayQuitApps { try await quit(app, timeout: timeout) }
    try requireNotRunning(app)
    defer {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: app.url, configuration: configuration, completionHandler: nil)
    }
    try await work()
}

/// Asks, and never forces: the app can have unsaved work.
private func quit(_ app: InstalledApp, timeout: Duration) async throws {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID), start = ContinuousClock.now
    for copy in running { copy.terminate() }
    var isInFront = false
    while app.isRunning, start.duration(to: .now) < timeout {
        try await Task.sleep(for: .milliseconds(200))
        // Still there, so it probably asks the user something.
        if !isInFront, start.duration(to: .now) > .seconds(2) {
            isInFront = true
            await NSApplication.shared.yieldActivation(toApplicationWithBundleIdentifier: app.bundleID)
            running.first?.activate()
        }
    }
}

private func brew(_ command: String, _ token: String) async throws {
    guard let prefix = Homebrew.prefix else { throw InstallError("Homebrew not found") }
    try await withWorkFolder { folder in
        // Without a terminal, sudo gets the password through this helper; Homebrew passes SUDO_ASKPASS on.
        let askpass = folder.appending(path: "askpass")
        try #"""
        #!/bin/sh
        exec /usr/bin/osascript -e 'text returned of (display dialog "Homebrew needs your password for this app." with title "Patchino" default answer "" with hidden answer)'
        """#.write(to: askpass, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpass.path)
        try await run("\(prefix)/bin/brew", [command, "--cask", token], environment: ["SUDO_ASKPASS": askpass.path])
    }
}

/// Patchino itself is replaced while it runs, and restarts afterwards.
func replace(_ app: InstalledApp, from url: URL, sha256: String?) async throws {
    // An app that may be quit stays open during the download.
    if !app.isPatchino, !mayQuitApps { try requireNotRunning(app) }
    try await withWorkFolder { folder in
        let (temporary, response) = try await URLSession.shared.download(from: url)
        let file = folder.appending(path: "download")
        try FileManager.default.moveItem(at: temporary, to: file)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError("Download failed") }
        if let sha256 {
            guard try checksum(of: file) == sha256 else { throw InstallError("The download does not match its checksum") }
        }

        let magic = try FileHandle(forReadingFrom: file).read(upToCount: 4) ?? Data()
        if magic == Data("xar!".utf8) { return try await installPackage(file, sha256: sha256, for: app, staging: folder) }

        try await install(from: file, over: app, staging: folder)
    }
}

/// Unpacks a zip, a tar or a disk image, and installs what is in it.
func install(from file: URL, over app: InstalledApp, staging: URL) async throws {
    let contents = staging.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    if try FileHandle(forReadingFrom: file).read(upToCount: 2) == Data("PK".utf8) {
        try await run("/usr/bin/ditto", ["-xk", file.path, contents.path])
    } else {
        let isTar = (try? await run("/usr/bin/tar", ["-xf", file.path, "-C", contents.path])) != nil
        // tar takes a disk image that starts with zeros for an empty archive.
        if try !isTar || FileManager.default.contentsOfDirectory(atPath: contents.path).isEmpty {
            // The answer accepts a license some disk images show first.
            try await run("/usr/bin/hdiutil", ["attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", contents.path], input: "Y\n")
            let outcome = await result { try await installContents(of: contents, over: app, staging: staging) }
            _ = try? await run("/usr/bin/hdiutil", ["detach", contents.path, "-force"])
            return try outcome.get()
        }
    }
    try await installContents(of: contents, over: app, staging: staging)
}

private func installContents(of folder: URL, over app: InstalledApp, staging: URL) async throws {
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsPackageDescendants)?.allObjects as? [URL] ?? []
    guard let new = files.first(where: { $0.pathExtension == "app" && InstalledApp(url: $0)?.bundleID == app.bundleID }) else {
        if let package = files.first(where: { $0.pathExtension == "pkg" }) {
            return try await installPackage(package, sha256: nil, for: app, staging: staging)
        }
        // Some developers put their disk image in a zip.
        guard let image = files.first(where: { $0.pathExtension == "dmg" }) else {
            throw InstallError("The download does not contain \(app.name)")
        }
        return try await install(from: image, over: app, staging: staging)
    }
    let staged = staging.appending(path: "new.app")
    try await run("/usr/bin/ditto", [new.path, staged.path])
    try requireMacOS(for: staged)
    try requireSameDeveloper(staged, as: app.url)
    try await requireAcceptedByMacOS(staged, as: "execute")
    try await whileNotRunning(app) {
        if app.isOwnedByRoot {
            let install = try replaceCommand(app.url, trash: trashLocation(for: app), check: appCheck(as: app.url))
            try await runAsAdministrator(inPrivateFolder(try await copyCommand(packed(staged)) + install))
        } else {
            try swap(app.url, with: staged)
        }
    }
}

/// Keeps the old app in the Trash, so a bad update can be put back.
func swap(_ old: URL, with new: URL) throws {
    let trashed = try moveToTrash(old)
    do { try FileManager.default.moveItem(at: new, to: old) }
    catch {
        if let trashed { try FileManager.default.moveItem(at: trashed, to: old) }
        throw error
    }
}

@discardableResult
func moveToTrash(_ app: URL) throws -> URL? {
    var trashed: NSURL?
    do { try FileManager.default.trashItem(at: app, resultingItemURL: &trashed) }
    catch CocoaError.fileWriteNoPermission {
        throw InstallError("Allow Patchino in System Settings > Privacy & Security > App Management")
    }
    return trashed as URL?
}

/// For moves done as administrator, which can't use the Trash API.
private func trashLocation(for app: InstalledApp) -> URL {
    .homeDirectory.appending(path: ".Trash/\(app.name) \(UUID().uuidString.prefix(8)).app")
}

/// The sources don't always say what a version needs, so ask the app itself before it replaces a working one.
func requireMacOS(_ macOS: Version = .macOS, for app: URL) throws {
    let minimum = Bundle(url: app)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String
    guard macOS.isAtLeast(minimum) else { throw InstallError("The new version needs macOS \(minimum ?? "")") }
}

/// Downloads made by Patchino carry no quarantine flag, so macOS would not run this notarization check itself.
func requireAcceptedByMacOS(_ item: URL, as type: String) async throws {
    do { try await run("/usr/sbin/spctl", ["--assess", "--type", type, item.path]) }
    catch { throw InstallError("macOS rejected the new version") }
}

func requirement(_ text: String) -> SecRequirement? {
    var requirement: SecRequirement?
    return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
}

func team(of code: SecStaticCode) -> String? {
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, team.wholeMatch(of: /[A-Z0-9]+/) != nil else { return nil }
    return team
}

private let otherDeveloper = InstallError("Could not verify that the update is from the same developer")

private func signed(by team: String?) -> String { "anchor apple generic" + (team.map { " and certificate leaf[subject.OU] = \"\($0)\"" } ?? "") }

/// The team that signed the installed app. An app without a valid signature can name any team and accept any update.
/// Only the signature, because some apps change their own files.
// shortcut: another developer's signed app in the same place passes, remember the first team per app when that matters
private func verifiedTeam(of code: SecStaticCode) throws -> String? {
    let team = team(of: code)
    guard let requirement = requirement(signed(by: team)),
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess else { throw otherDeveloper }
    return team
}

private func signature(of app: URL) throws -> SecStaticCode {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw otherDeveloper }
    return code
}

/// What an update of this app must satisfy: the app's own signing requirement, so same identifier and same developer.
/// Developers can write a weak one, so the team has to match too, in a certificate from Apple.
func updateRequirement(of app: URL) throws -> String {
    let code = try signature(of: app)
    var designated: SecRequirement?, text: CFString?
    guard SecCodeCopyDesignatedRequirement(code, [], &designated) == errSecSuccess, let designated,
          SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text else { throw otherDeveloper }
    return "(\(text)) and " + signed(by: try verifiedTeam(of: code))
}

/// Whether an update of this app can be checked at all. Apps without a signature, or signed without a certificate, can't.
func hasVerifiableDeveloper(_ app: URL) -> Bool { (try? updateRequirement(of: app)) != nil }

func requireSameDeveloper(_ new: URL, as old: URL) throws {
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSRestrictSymlinks)
    guard let requirement = requirement(try updateRequirement(of: old)),
          SecStaticCodeCheckValidity(try signature(of: new), flags, requirement) == errSecSuccess else { throw otherDeveloper }
}

private func checksum(of file: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
}

/// One file, because root can't safely copy a folder that another program can change during the copy.
func packed(_ app: URL) async throws -> URL {
    let file = app.deletingLastPathComponent().appending(path: "update.tar")
    // BINARY: otherwise tar rewrites names such as "é", and the signature no longer fits.
    try await run("/usr/bin/tar", ["-cf", file.path, "--options=hdrcharset=BINARY", "-C", app.deletingLastPathComponent().path, app.lastPathComponent])
    return file
}

/// Another program can change every file of the user, also while the password dialog is open.
/// So what runs as administrator works in a folder that only root can reach.
func inPrivateFolder(_ commands: String, workFolder: String = "/private/var/root") -> String {
    // rename: unlike mv it never copies and never follows a link in the last place.
    // confined: macOS itself keeps the command from changing anything outside the folder.
    // The trap leaves old.app alone: that is the only copy when putting it back failed.
    """
    set -e
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    umask 022
    refuse() { echo \(quoted(otherDeveloper.errorDescription!)) >&2; exit 1; }
    lost() { echo "The old app is in $work" >&2; exit 1; }
    rename() { perl -e 'rename($ARGV[0], $ARGV[1]) or die "$!\\n"' "$1" "$2"; }
    ownFolder() { [ "$(stat -f '%HT %u' "$1")" = "Directory $(id -u)" ]; }
    confined() { sandbox-exec -D "WORK=$(cd "$work" && pwd -P)" -p '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath (param "WORK")))' "$@"; }
    work=$(mktemp -d \(quoted(workFolder + "/Patchino.XXXXXXXX")))
    trap 'rm -rf "$work/new.app" "$work"/update.*; rmdir "$work" 2>/dev/null || true' EXIT
    \(commands)
    """
}

/// Puts the file that Patchino checked in the private folder, and nothing else.
func copyCommand(_ update: URL, sha256: String? = nil) throws -> String {
    let copy = "\"$work/\(update.lastPathComponent)\""
    return """
    cp \(quoted(update.path)) \(copy)
    [ "$(shasum -a 256 < \(copy))" = '\(try sha256 ?? checksum(of: update))  -' ] || refuse

    """
}

/// `requireSameDeveloper` and `requireAcceptedByMacOS` for the app `$new`, as shell commands.
func appCheck(as app: URL) throws -> String {
    // Plain --strict also refuses Finder data, which requireSameDeveloper accepts: that would fail after the password.
    "codesign --verify --deep --strict=symlinks --all-architectures -R=\(quoted(try updateRequirement(of: app))) \"$new\" && spctl --assess --type execute \"$new\""
}

/// Replaces the app with the one in update.tar. A signature says nothing about permissions, so those are set here.
func replaceCommand(_ app: URL, trash: URL, check: String) -> String {
    """
    new="$work/new.app"
    confined tar -xof "$work/update.tar" -C "$work" --no-same-permissions --mac-metadata new.app
    ownFolder "$new" || refuse
    find "$new" -exec chmod -h -N {} + ! -type l -exec chmod a+rX,u-s,g-s,go-w {} +
    { \(check); } >/dev/null 2>&1 || refuse
    \(takeAwayCommand(app))
    rename "$new" \(quoted(app.path)) || { rename "$work/old.app" \(quoted(app.path)) || lost; exit 1; }
    rename "$work/old.app" \(quoted(trash.path)) 2>/dev/null || rm -rfx "$work/old.app"
    """
}

// shortcut: fails when the home folder is on another volume, let the Finder do it when someone has that
func uninstallCommand(_ app: URL, trash: URL) -> String {
    """
    \(takeAwayCommand(app))
    rename "$work/old.app" \(quoted(trash.path)) || { rename "$work/old.app" \(quoted(app.path)) || lost; exit 1; }
    """
}

/// Checked again after the move: another program can put something else in that place, but not a folder of root.
private func takeAwayCommand(_ app: URL) -> String {
    """
    ownFolder \(quoted(app.path)) || refuse
    rename \(quoted(app.path)) "$work/old.app"
    ownFolder "$work/old.app" || lost
    """
}

/// `requireSameDeveloper(package:team:)` and the installation, for update.pkg.
func installPackageCommand(team: String, install: String = "installer -pkg \"$new\" -target /") -> String {
    """
    new="$work/update.pkg"
    { signature=$(pkgutil --check-signature "$new") &&
      case $(printf '%s\\n' "$signature" | sed -n 's/^ *1\\. //p' | head -n 1) in "Developer ID Installer: "*" (\(team))") ;; *) false ;; esac &&
      spctl --assess --type install "$new"; } >/dev/null 2>&1 || refuse
    \(install)
    """
}

private func installPackage(_ package: URL, sha256: String?, for app: InstalledApp, staging: URL) async throws {
    // The installer wants this extension, and the check below reads text with the file name in it.
    let update = staging.appending(path: "update.pkg")
    try FileManager.default.copyItem(at: package, to: update)
    let copy = try copyCommand(update, sha256: sha256)
    guard let team = try verifiedTeam(of: signature(of: app.url)) else { throw otherDeveloper }
    try await requireSameDeveloper(package: update, team: team)
    try await whileNotRunning(app) { try await runAsAdministrator(inPrivateFolder(copy + installPackageCommand(team: team))) }
}

private func quoted(_ text: String) -> String { "'\(text.replacing("'", with: "'\\''"))'" }

private func runAsAdministrator(_ script: String) async throws {
    do {
        // Without env -i, root's Perl and shell would get variables that another program can set, such as PERL5OPT.
        try await run("/usr/bin/env", ["-i", "/usr/bin/osascript", "-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges", "-e", "end run", script])
    } catch let error as InstallError { throw InstallError(shellError(error.localizedDescription)) }
}

/// The last line of "0:41: execution error: installer: Package name is X\rinstaller: No space left on device (1)".
func shellError(_ text: String) -> String {
    text.replacing(#/^.*?execution error: /#, with: "").replacing(#/ \(-?\d+\)$/#, with: "").split(whereSeparator: \.isNewline).last.map(String.init) ?? text
}

/// Give the package a fixed name first, because its name is part of the text this reads.
func requireSameDeveloper(package: URL, team: String) async throws {
    guard let signature = try? await run("/usr/sbin/pkgutil", ["--check-signature", package.path]),
          isInstaller(signature: signature, from: team) else { throw otherDeveloper }
    try await requireAcceptedByMacOS(package, as: "install")
}

/// Certificate 1 is the one that signed the package. The team is at the end, after a company name that can contain anything.
func isInstaller(signature: String, from team: String) -> Bool {
    guard let signer = signature.firstMatch(of: /(?m)^ +1\. (.+)$/)?.1 else { return false }
    return signer.hasPrefix("Developer ID Installer: ") && signer.hasSuffix(" (\(team))")
}

private func withWorkFolder(_ work: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "Patchino-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    try await work(folder)
}

@discardableResult
func run(_ tool: String, _ arguments: [String], input: String = "", environment: [String: String] = [:]) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            let process = Process(), output = Pipe(), stdin = Pipe()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardOutput = output
            process.standardError = output
            process.standardInput = stdin
            do {
                try process.run()
                try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? stdin.fileHandleForWriting.close()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    let reason = text.split(separator: "\n").last.map(String.init) ?? "code \(process.terminationStatus)"
                    throw InstallError(reason.contains("(-128)") ? "Canceled" : reason)
                }
                continuation.resume(returning: text)
            } catch { continuation.resume(throwing: error) }
        }
    }
}
