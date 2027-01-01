import Foundation

struct Cask: Sendable {
    let token: String
    let version: String
    let names: [String]
    let url: URL?
    let homepage: URL?
    let sha256: String?
    let autoUpdates: Bool
    let installsApp: Bool
    let installsPackage: Bool
    let runsHere: Bool
    /// Homebrew no longer installs or follows it, so its version stands still.
    let isDisabled: Bool
    /// The developer stopped too, so that version is the last one.
    let isFinal: Bool
}

/// Homebrew's public cask list, indexed by the app file and bundle identifiers each cask mentions.
struct CaskCatalog: Sendable {
    private var byAppFile: [String: [Cask]] = [:]
    private var byIdentifier: [String: [Cask]] = [:]
    private var byName: [String: [Cask]] = [:]

    init(json: Data, macOS: Version = .macOS) throws {
        guard let entries = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        // Entries describe the newest macOS; "variations" says what differs on an older one, often the last version that still runs there.
        // shortcut: later macOS versions use the entry as is, add their name when an app differs there
        let variation = [15: "arm64_sequoia", 26: "arm64_tahoe", 27: "arm64_golden_gate"][macOS.numbers[0]] ?? ""
        var originalFiles: [String: [Cask]] = [:]
        for var entry in entries {
            if let changes = (entry["variations"] as? [String: [String: Any]])?[variation] { entry.merge(changes) { $1 } }
            // shortcut: beta casks (token@beta) are ignored, match on installed channel if you start running betas
            guard let token = entry["token"] as? String, !token.contains("@"),
                  let version = entry["version"] as? String else { continue }
            let artifacts = entry["artifacts"] as? [[String: Any]] ?? []
            let checksum = entry["sha256"] as? String
            // {">=": ["14"]}, or "==" with every version that works.
            let systems = (entry["depends_on"] as? [String: Any])?["macos"] as? [String: [String]] ?? [:]
            let cask = Cask(
                token: token, version: version, names: entry["name"] as? [String] ?? [],
                url: (entry["url"] as? String).flatMap(URL.init(string:)),
                homepage: (entry["homepage"] as? String).flatMap(URL.init(string:)),
                sha256: checksum == "no_check" ? nil : checksum,
                autoUpdates: entry["auto_updates"] as? Bool ?? false,
                installsApp: artifacts.contains { $0["app"] != nil },
                installsPackage: artifacts.contains { $0["pkg"] != nil },
                runsHere: macOS.isAtLeast(systems[">="]?.first) && systems["=="]?.contains("\(macOS.numbers[0])") != false,
                isDisabled: entry["disabled"] as? Bool ?? false,
                isFinal: ["discontinued", "unmaintained"].contains(entry["disable_reason"] as? String)
            )
            var files: Set<String> = [], identifiers: Set<String> = []
            for artifact in artifacts {
                if artifact["app"] != nil {
                    let target = artifact["target"].map(strings) ?? strings(in: artifact["app"]!)
                    files.formUnion(target.map(lastComponent))
                    // Homebrew renames some apps. Installed by hand, they keep the name the developer gave them.
                    if artifact["target"] != nil, let original = (artifact["app"] as? [Any])?.first as? String {
                        originalFiles[lastComponent(original), default: []].append(cask)
                    }
                }
                // pkg casks don't list their app, but their cleanup rules name its path or identifier.
                for text in strings(in: [artifact["uninstall"], artifact["zap"]].compactMap { $0 }) {
                    let last = lastComponent(text)
                    if last.hasSuffix(".app") { files.insert(last) }
                    else { identifiers.insert(last.replacing(/\.(plist|savedstate)$/, with: "")) }
                }
            }
            for file in files { byAppFile[file, default: []].append(cask) }
            // A cask that installs an app names its file, so an identifier in its cleanup rules may belong to another app.
            guard !cask.installsApp else { continue }
            for identifier in identifiers { byIdentifier[identifier, default: []].append(cask) }
            guard cask.installsPackage else { continue }
            for name in cask.names { byName[name, default: []].append(cask) }
        }
        // Only when it can't be another app: several casks rename "Eclipse.app".
        for (file, casks) in originalFiles where byAppFile[file] == nil && casks.count == 1 { byAppFile[file] = casks }
    }

    func cask(for app: InstalledApp) -> Cask? {
        cask(appFile: app.url.lastPathComponent, bundleID: app.bundleID)
    }

    func cask(appFile: String, bundleID: String) -> Cask? {
        let name = appFile.replacing(/\.app$/, with: "")
        let candidates = (byAppFile[appFile.lowercased()] ?? []) + (byName[name] ?? []) + (byIdentifier[bundleID.lowercased()] ?? [])
        // Bundles and variants (microsoft-office, nextcloud-vfs) also match; the plain cask has the app's name or the shortest token.
        return candidates.min {
            ($0.names.contains(name) ? 0 : 1, $0.token.count, $0.token) < ($1.names.contains(name) ? 0 : 1, $1.token.count, $1.token)
        }
    }
}

private func lastComponent(_ path: String) -> String {
    (path as NSString).lastPathComponent.lowercased()
}

private func strings(in value: Any) -> [String] {
    switch value {
    case let text as String: [text]
    case let list as [Any]: list.flatMap(strings)
    case let object as [String: Any]: object.values.flatMap(strings)
    default: []
    }
}
