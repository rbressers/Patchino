import Foundation

/// What the reports say about the installed version of an app.
enum Safety: Sendable { case hole, noKnownHole, unknown }

/// The versions of apps with a known security hole. A daily job makes the list from public security reports, see KnownHoles/.
/// The whole list is downloaded and compared here, so nobody learns which apps someone has.
struct KnownHoles: Decodable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        /// Every range is [first version, first version that is fixed].
        let versions: [[String]]
        /// The newest report doesn't say which versions it is about.
        var unclear: Bool
        /// The same for each hole that is used in attacks.
        let exploited: [String: [[String]]]

        func safety(of version: String, build: String?) -> Safety {
            if versions.contains(where: { contains($0, version, build) }) { return .hole }
            // Only when it is newer than every known hole: between two holes, a report may have left out a version.
            guard !unclear, let fixed = versions.last?.last, isUpdate(latest: fixed, installed: version, build: build) == false else { return .unknown }
            return .noKnownHole
        }

        func attacks(on version: String, build: String?) -> [String] {
            exploited.filter { $0.value.contains { contains($0, version, build) } }.map(\.key).sorted()
        }

        private func contains(_ range: [String], _ version: String, _ build: String?) -> Bool {
            // An app that only says "15" may be any 15.x.
            guard range.count == 2, version.contains(".") || Version(version)?.numbers.first != Version(range[1])?.numbers.first else { return false }
            return isUpdate(latest: range[1], installed: version, build: build) == true && isUpdate(latest: range[0], installed: version, build: build) != true
        }

        /// A fix that is far ahead of the newest version is counted in another way.
        func countsLike(_ version: String, latest: String?) -> Bool {
            guard let fixed = versions.last?.last.flatMap(Version.init)?.numbers.first, let current = Version(version)?.numbers.first else { return false }
            // Without a source for the newest version, as for Safari, leave room for updates that were missed.
            return fixed <= max(current, latest.flatMap(Version.init)?.numbers.first ?? current * 3 / 2 + 3)
        }
    }

    /// The day of the newest report, as "2026-12-30".
    let until: String
    private let casks: [String: Entry]
    /// By maker and name, for apps outside the catalog.
    private let apps: [String: Entry]

    func entry(for app: InstalledApp, cask: String?, latest: String?, now: Date = Date()) -> Entry? {
        guard var entry = cask.flatMap({ casks[$0] }) ?? apps[Self.key(bundleID: app.bundleID, name: app.name)],
              entry.countsLike(app.version ?? "", latest: latest) else { return nil }
        // New holes come out every day, so an old list can't say that there are none.
        let isRecent = (try? Date(until, strategy: .iso8601.year().month().day())).map { now.timeIntervalSince($0) < 7 * 24 * 60 * 60 }
        // Ahead of the newest version: a helper app with its own way of counting.
        let isAhead = (Version(app.version ?? "")?.numbers.first ?? 0) > (latest.flatMap(Version.init)?.numbers.first ?? .max)
        if isRecent != true || isAhead { entry.unclear = true }
        return entry
    }

    /// "com.microsoft.rdc.macos" and "Microsoft Remote Desktop" -> "microsoft/remotedesktop". The job makes the same keys.
    static func key(bundleID: String, name: String) -> String {
        func plain(_ text: Substring) -> String { text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
        let maker = plain(bundleID.split(separator: ".").dropFirst().first ?? "")
        let name = plain(name[...])
        return "\(maker)/\(name.hasPrefix(maker) && name != maker ? String(name.dropFirst(maker.count)) : name)"
    }

    /// Today's list, or the last one that came in.
    static func load() async -> KnownHoles? {
        let file = URL.applicationSupportDirectory.appending(path: "Patchino/known-holes.json")
        if let data = try? await fetch("https://patchino.activeinteractive.nl/known-holes.json"),
           let holes = try? JSONDecoder().decode(KnownHoles.self, from: data) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return holes
        }
        return try? JSONDecoder().decode(KnownHoles.self, from: Data(contentsOf: file))
    }
}
