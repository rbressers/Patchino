import Foundation

struct InstalledApp: Sendable {
    enum Origin: Sendable { case macAppStore, iOSAppStore, apple, other }

    let url: URL
    let name: String
    let bundleID: String
    let version: String?
    let build: String?
    let origin: Origin
    let sparkleFeed: URL?
    let gitHubRepo: String?
    /// Needs Rosetta, which macOS 28 no longer has for apps.
    let isIntelOnly: Bool

    init?(url: URL) {
        let files = FileManager.default
        let isIOS = files.fileExists(atPath: url.appending(path: "WrappedBundle").path)
        let plist = url.appending(path: isIOS ? "WrappedBundle/Info.plist" : "Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) else { return nil }

        self.url = url
        name = url.deletingPathExtension().lastPathComponent
        bundleID = info["CFBundleIdentifier"] as? String ?? ""
        build = info["CFBundleVersion"] as? String
        version = info["CFBundleShortVersionString"] as? String ?? build
        // Some apps set their feed from code, which Sparkle stores in the app's preferences.
        let feed = info["SUFeedURL"] as? String ?? CFPreferencesCopyAppValue("SUFeedURL" as CFString, bundleID as CFString) as? String
        sparkleFeed = feed.flatMap(URL.init(string:))
        gitHubRepo = (try? String(contentsOf: url.appending(path: "Contents/Resources/app-update.yml"), encoding: .utf8))
            .flatMap(gitHubRepo(updateConfig:))
        // Not through Bundle, which remembers the answer from before an update.
        let processors = CFBundleCopyExecutableArchitecturesForURL(url as CFURL) as? [Int] ?? []
        isIntelOnly = processors.contains(NSBundleExecutableArchitectureX86_64) && !processors.contains(NSBundleExecutableArchitectureARM64)
        origin = if isIOS { .iOSAppStore }
            else if files.fileExists(atPath: url.appending(path: "Contents/_MASReceipt").path) { .macAppStore }
            else if bundleID.hasPrefix("com.apple.") { .apple }
            else { .other }
    }

    /// Only tests change this.
    @TaskLocal static var ownPath = Bundle.main.bundlePath
    /// The copy that is running now.
    var isPatchino: Bool { url.path == Self.ownPath }

    /// Installed by a package as root, so replacing it needs an administrator.
    var isOwnedByRoot: Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.ownerAccountID] as? Int) == 0
    }

    /// Has its own updater that hasn't been switched off. Electron apps without update config don't count.
    var updatesItself: Bool {
        guard FileManager.default.fileExists(atPath: url.appending(path: "Contents/Frameworks/Sparkle.framework").path) else { return gitHubRepo != nil }
        return CFPreferencesCopyAppValue("SUEnableAutomaticChecks" as CFString, bundleID as CFString) as? Bool ?? true
    }

    static let folders = [URL(filePath: "/Applications"), URL.homeDirectory.appending(path: "Applications")]

    /// Apps in /Applications and ~/Applications, including one folder deep ("Utilities", "SketchUp 2022"), and Patchino itself.
    static func scan() -> [InstalledApp] {
        var apps = folders.flatMap { root in
            contents(root).flatMap { $0.pathExtension == "app" ? [$0] : contents($0).filter { $0.pathExtension == "app" } }
        }
        // macOS runs a fresh download from a read-only place until it is moved, and there it can't be replaced.
        let own = Bundle.main.bundleURL
        if own.pathExtension == "app", !apps.contains(where: { $0.path == own.path }), FileManager.default.isWritableFile(atPath: own.deletingLastPathComponent().path) {
            apps.append(own)
        }
        return apps.compactMap(InstalledApp.init).filter { app in
            // Web apps saved from a browser have no version of their own.
            !["com.apple.Safari.WebApp.", "com.google.Chrome.app.", "com.microsoft.edgemac.app."].contains { app.bundleID.hasPrefix($0) }
        }
    }

    private static func contents(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }
}

/// Comes out once for everything that changes within three seconds, and once for everything that changes while nobody is waiting for it.
/// Never stops, because Patchino listens for as long as it runs.
func changes(in folders: [URL]) -> AsyncStream<Void> {
    final class Listener: Sendable {
        let tell: @Sendable () -> Void
        init(tell: @escaping @Sendable () -> Void) { self.tell = tell }
    }
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let listener = Unmanaged.passRetained(Listener { continuation.yield() })
        var context = FSEventStreamContext(version: 0, info: listener.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        guard let stream = FSEventStreamCreate(nil, { _, listener, _, _, _, _ in
            listener.map { Unmanaged<Listener>.fromOpaque($0).takeUnretainedValue().tell() }
        }, &context, folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3, 0) else { return continuation.finish() }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }
}

/// "owner/repo" from electron-updater's app-update.yml.
// shortcut: only the GitHub provider, add "generic" when an app missing from the Homebrew catalog uses it
func gitHubRepo(updateConfig yaml: String) -> String? {
    func value(_ key: String) -> String? {
        yaml.split(separator: "\n").first { $0.hasPrefix("\(key): ") }
            .map { $0.dropFirst(key.count + 2).trimmingCharacters(in: .whitespaces) }
    }
    guard value("provider") == "github", let owner = value("owner"), let repo = value("repo") else { return nil }
    return "\(owner)/\(repo)"
}
