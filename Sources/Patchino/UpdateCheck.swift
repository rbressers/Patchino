import Foundation

enum Status: Int, Comparable, Sendable {
    /// Skipped: there is an update, but the user doesn't want it.
    case update, failed, unknown, current, skipped
    static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
}

/// How Patchino gets a newer version onto this Mac.
enum Route: Sendable {
    case homebrew(token: String, needsPassword: Bool)
    case microsoft(id: String)
    case download(URL, sha256: String?, needsPassword: Bool)
    case appStore(URL)
    case website(URL)
    case openApp
}

struct Release: Sendable {
    let version: String
    var route: Route?
    let source: String
    /// What the developer says about this version, and a page with more.
    var notes: String?
    var page: URL?
}

struct AppRow: Identifiable, Sendable {
    let app: InstalledApp
    let release: Release?
    let selfUpdating: Bool
    /// Set when Homebrew installed this app.
    let homebrewToken: String?
    var status: Status
    /// Updated since the last check. Keeps the row in its place, or it would seem to vanish from the list.
    var wasJustUpdated = false
    /// The known security holes of this app, in any version.
    var holes: KnownHoles.Entry? { didSet { safety = holes?.safety(of: app.version ?? "", build: app.build) ?? .unknown } }
    private(set) var safety = Safety.unknown
    /// The version before the last update had one. Also keeps the row in its place.
    private var hadKnownHole = false

    /// Known holes in the installed version that are used in attacks.
    var attacks: [String] { holes?.attacks(on: app.version ?? "", build: app.build) ?? [] }
    /// Apps with a known hole come first.
    var rank: Int { (safety == .hole || hadKnownHole ? 0 : 10) + order.rawValue }
    static let sortOrder = [KeyPathComparator(\AppRow.rank), KeyPathComparator(\AppRow.name, comparator: .localizedStandard)]
    var order: Status { wasJustUpdated ? .update : status == .skipped ? .current : status }
    var id: String { app.url.path }
    var name: String { app.name }
    var installed: String { app.version ?? "–" }
    func matches(_ search: String) -> Bool { search.isEmpty || name.localizedStandardContains(search) }
    var latest: String {
        switch status {
        case .current: wasJustUpdated ? "Updated" : "Up to date"
        case .failed: "Source unreachable"
        case .unknown:
            switch app.origin {
            case .apple: "Via macOS"
            case .macAppStore, .iOSAppStore: "Not in App Store"
            case .other: "No source found"
            }
        case .update: newest
        case .skipped: "Skipped \(newest)"
        }
    }
    var newest: String { release.map { String($0.version.prefix { $0 != "," }) } ?? "–" }

    /// Where a click on the name leads. The address can come from the feed of an app, so nothing but a web page:
    /// a link can also open a file or start an app.
    var page: URL? {
        if case .appStore(let page) = release?.route { return page }
        return release?.page.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
    }

    /// Patchino can install this without asking anything.
    var isAutomatable: Bool {
        switch release?.route {
        case .homebrew(_, let needsPassword), .download(_, _, let needsPassword): !needsPassword
        case .microsoft: true
        case .appStore, .website, .openApp, nil: false
        }
    }

    // shortcut: majors from 20 up count as rolling numbers (Firefox 162), read real license terms if a paid app ever passes 20
    var isMajorUpdate: Bool {
        guard status == .update, !app.isPatchino, let new = Version(release?.version ?? "")?.numbers.first,
              let current = Version(app.version ?? "")?.numbers.first else { return false }
        if case .appStore = release?.route { return false }
        return new > current && new < 20
    }

    /// Whether this update is the version that was skipped. Of a new major version that is every release, or the next small fix would bring it back.
    func isSkipped(_ version: String) -> Bool {
        release?.version == version || (isMajorUpdate && Version(newest)?.numbers.first == Version(version)?.numbers.first)
    }

    init(app: InstalledApp, release: Release?, selfUpdating: Bool, homebrewToken: String? = nil, failed: Bool = false) {
        self.app = app
        self.release = release
        self.selfUpdating = selfUpdating
        self.homebrewToken = homebrewToken
        status = switch isUpdate(latest: release?.version ?? "", installed: app.version ?? "", build: app.build) {
        case true?: .update
        case false?: .current
        case nil: failed ? .failed : .unknown
        }
    }

    /// The same release compared with what is on disk now.
    func rescanned() -> AppRow? {
        InstalledApp(url: app.url).map {
            var row = AppRow(app: $0, release: release, selfUpdating: selfUpdating, homebrewToken: homebrewToken)
            row.holes = holes
            row.hadKnownHole = safety == .hole || hadKnownHole
            return row
        }
    }
}

struct CheckResult: Sendable {
    let rows: [AppRow]
    /// Whether the catalog could be read. A single unreachable feed doesn't make a check fail, or one dead feed would mean checking forever.
    let isComplete: Bool
}

func checkInstalledApps() async -> CheckResult {
    let apps = InstalledApp.scan()
    async let catalogResult = result { try await CaskCatalog(json: fetch("https://formulae.brew.sh/api/cask.json")) }
    async let macStoreResult = result { try await appStoreReleases(apps.filter { $0.origin == .macAppStore }, entity: "macSoftware") }
    async let iOSStoreResult = result { try await appStoreReleases(apps.filter { $0.origin == .iOSAppStore }, entity: "software") }
    async let holesResult = KnownHoles.load()
    let (catalog, macStore, iOSStore, holes) = await (catalogResult, macStoreResult, iOSStoreResult, holesResult)
    let storeUpdatesItself = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.commerce.plist")?["AutoUpdate"] as? Bool ?? true
    let microsoft = microsoftUpdateIDs()
    let finder = GitHubFinder()

    let rows = await withTaskGroup(of: AppRow.self) { group in
        for app in apps {
            group.addTask {
                switch app.origin {
                case .macAppStore, .iOSAppStore:
                    let store = app.origin == .macAppStore ? macStore : iOSStore
                    let release = try? store.get()[app.bundleID]
                    return AppRow(app: app, release: release, selfUpdating: storeUpdatesItself, failed: (try? store.get()) == nil)
                case .apple:
                    return AppRow(app: app, release: nil, selfUpdating: true)
                case .other where app.isPatchino:
                    return AppRow(app: app, release: await finder.release(for: app), selfUpdating: false)
                case .other:
                    return await check(app, catalog: catalog, microsoftID: microsoft[app.url.path], finder: finder)
                }
            }
        }
        return await group.reduce(into: [AppRow]()) { rows, row in
            var row = row
            row.holes = holes?.entry(for: row.app, cask: try? catalog.get().cask(for: row.app)?.token, latest: row.release?.version)
            rows.append(row)
        }
    }
    return CheckResult(rows: rows, isComplete: (try? catalog.get()) != nil)
}

private func check(_ app: InstalledApp, catalog: Result<CaskCatalog, Error>, microsoftID: String?, finder: GitHubFinder) async -> AppRow {
    let cask = try? catalog.get().cask(for: app)
    let selfUpdating = cask?.autoUpdates == true || app.updatesItself
    let homebrewToken = cask.flatMap { Homebrew.manages($0.token) ? $0.token : nil }
    var releases: [Release] = []
    var failed = (try? catalog.get()) == nil

    let known = cask.flatMap { caskRelease($0, for: app, homebrewToken: homebrewToken, microsoftID: microsoftID) }
    if let known, cask?.isDisabled == false { releases.append(known) }
    do {
        if let feed = app.sparkleFeed, let release = try sparkleRelease(appcast: await fetch(feed.absoluteString), needsPassword: app.isOwnedByRoot) {
            releases.append(release)
        }
        if let repo = app.gitHubRepo {
            let base = "https://github.com/\(repo)/releases/latest/download/"
            if let release = electronRelease(manifest: try await fetch(base + "latest-mac.yml"), base: base, needsPassword: app.isOwnedByRoot) { releases.append(release) }
        }
    } catch { failed = true }
    // Last, because these only open a page, and on a tie the first one wins.
    if let cask, cask.isDisabled { releases += [known, await finder.release(ofDisabled: cask, for: app)].compactMap { $0 } }

    // Either side can lag or be mismatched, so the highest version wins; on a tie the catalog, which has checksums.
    var best: Release?
    for release in releases {
        guard let version = Version(release.version) else { continue }
        if let current = best.flatMap({ Version($0.version) }), current >= version { continue }
        best = release
    }
    // The catalog has no notes, but the developer may have them for the same version.
    if let version = best.flatMap({ Version($0.version) }), let noted = releases.first(where: { $0.notes != nil && Version($0.version) == version }) {
        best?.notes = noted.notes
        if let page = noted.page { best?.page = page }
    }
    if best == nil, !failed { best = await finder.release(for: app) }
    if case .download(let url, _, _) = best?.route, !hasVerifiableDeveloper(app.url) {
        best?.route = routeByHand(download: url, homepage: cask?.homepage, updatesItself: selfUpdating)
    }
    return AppRow(app: app, release: best, selfUpdating: selfUpdating, homebrewToken: homebrewToken, failed: failed)
}

/// What Homebrew knows about an app. A disabled cask can still show that there is a newer version, but not that there is none.
func caskRelease(_ cask: Cask, for app: InstalledApp, homebrewToken: String?, microsoftID: String?) -> Release? {
    guard cask.runsHere, !cask.isDisabled || cask.isFinal || isUpdate(latest: cask.version, installed: app.version ?? "", build: app.build) == true else { return nil }
    let page = cask.url.flatMap(gitHubReleasePage) ?? cask.homepage
    // Most casks are disabled because macOS doesn't accept the app, and then Patchino can't install it either.
    let route: Route? = if cask.isDisabled { page.map(Route.website) }
        else if let homebrewToken { .homebrew(token: homebrewToken, needsPassword: cask.installsPackage) }
        else if let microsoftID { .microsoft(id: microsoftID) }
        else if let url = cask.url, cask.installsApp || cask.installsPackage {
            .download(url, sha256: cask.sha256, needsPassword: cask.installsPackage || app.isOwnedByRoot)
        }
        else if cask.autoUpdates || app.updatesItself { .openApp }
        else { nil }
    return Release(version: cask.version, route: route, source: "Homebrew catalog (\(cask.token))", page: page)
}

private func appStoreReleases(_ apps: [InstalledApp], entity: String) async throws -> [String: Release] {
    guard !apps.isEmpty else { return [:] }
    var url = URLComponents(string: "https://itunes.apple.com/lookup")!
    url.queryItems = [
        URLQueryItem(name: "bundleId", value: apps.flatMap { [$0.bundleID, shortened($0.bundleID)].compactMap { $0 } }.joined(separator: ",")),
        URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
        URLQueryItem(name: "entity", value: entity),
    ]
    return try appStoreReleases(json: await fetch(url.string!), for: apps)
}

func appStoreReleases(json: Data, for apps: [InstalledApp], macOS: Version = .macOS) throws -> [String: Release] {
    struct Lookup: Decodable {
        struct Item: Decodable { let bundleId: String?, version: String?, trackName: String?, trackViewUrl: String?, releaseNotes: String?, minimumOsVersion: String? }
        let results: [Item]
    }
    let items = try JSONDecoder().decode(Lookup.self, from: json).results
    var releases: [String: Release] = [:]
    for app in apps {
        let item = items.first { $0.bundleId == app.bundleID } ?? items.first { item in
            // Replaced by a new app in the store, which does not update this one. Once that is installed, there is nothing left to offer.
            item.bundleId != nil && item.bundleId == shortened(app.bundleID) && item.trackName?.hasPrefix(app.name) == true
                && macOS.isAtLeast(item.minimumOsVersion) && !apps.contains { $0.bundleID == item.bundleId }
        }
        guard let item, let version = item.version else { continue }
        let page = item.trackViewUrl.flatMap { URL(string: $0.replacing(/^https/, with: "macappstore")) }
        releases[app.bundleID] = Release(version: version, route: page.map(Route.appStore), source: "App Store", notes: item.releaseNotes, page: item.trackViewUrl.flatMap(URL.init(string:)))
    }
    return releases
}

/// The name a developer often gives the successor of an app: "com.apple.iWork.Keynote" -> "com.apple.Keynote".
func shortened(_ bundleID: String) -> String? {
    let parts = bundleID.split(separator: ".")
    return parts.count > 3 ? (parts.prefix(2) + parts.suffix(1)).joined(separator: ".") : nil
}

func sparkleRelease(appcast: Data, needsPassword: Bool = false, macOS: Version = .macOS) throws -> Release? {
    let items = try XMLDocument(data: appcast, options: .nodeLoadExternalEntitiesNever).nodes(forXPath: "//item[not(*[local-name()='channel'])]")
    let releases = try items.compactMap { item -> (Version, Release)? in
        let text = try ["shortVersionString", "version"].lazy.compactMap { key in
            try item.nodes(forXPath: "*[local-name()='\(key)'] | enclosure/@*[local-name()='\(key)']").first?.stringValue
        }.first
        guard let text, let version = Version(text),
              macOS.isAtLeast(try item.nodes(forXPath: "*[local-name()='minimumSystemVersion']").first?.stringValue) else { return nil }
        let url = try item.nodes(forXPath: "enclosure/@url").first?.stringValue.flatMap(URL.init(string:))
        // Never looks past the next tag: with tags that are not closed, that would take minutes and hold up the check.
        let notes = try item.nodes(forXPath: "description").first?.stringValue?.replacing(/(?s)<style(?:(?!<style).)*?<\/style>|<[^<>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let page = try item.nodes(forXPath: "*[local-name()='releaseNotesLink'] | link").first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (version, Release(
            version: text, route: url.map { .download($0, sha256: nil, needsPassword: needsPassword || $0.pathExtension == "pkg") }, source: "Developer's update feed",
            notes: notes?.isEmpty == false ? notes : nil, page: page.flatMap(URL.init(string:))))
    }
    return releases.max { $0.0 < $1.0 }?.1
}

/// Release notes as text with some style. They come from the internet, so nothing is loaded and only links to web pages stay.
func readableNotes(_ notes: String) -> AttributedString {
    var isCode = false
    let lines = String(notes.prefix(10_000)).replacing(/(?s)<!--.*?-->/, with: "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).compactMap { line -> String? in
        if line.prefixMatch(of: /\s*(?:```|~~~)/) != nil { isCode.toggle(); return nil }
        if isCode { return String(line) }
        if line.wholeMatch(of: /\s*(?:-{3,}|\*{3,}|_{3,})\s*/) != nil { return "" }
        // Without images and tags of a web page.
        let line = String(line).replacing(/!\[[^\]]*\]\([^)]*\)|<\/?[a-z][^<>]*>/, with: "")
        if let heading = line.wholeMatch(of: /\s*#{1,6}\s+(.+?)[\s#]*/)?.1 { return "**\(heading.replacing("**", with: ""))**" }
        return line.replacing(/^(\s*)[*+-]\s+/) { "\($0.1)• " }
    }
    let text = lines.joined(separator: "\n").replacing(/\n\s*\n(\s*\n)+/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    var result = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    for run in result.runs where run.link.map({ !["http", "https"].contains($0.scheme?.lowercased()) }) ?? false { result[run.range].link = nil }
    return result
}

func electronRelease(manifest: Data, base: String, needsPassword: Bool = false) -> Release? {
    let yaml = String(decoding: manifest, as: UTF8.self)
    guard let version = yaml.firstMatch(of: /(?m)^version: *(\S+)/)?.1 else { return nil }
    let files = yaml.matches(of: /(?m)^ *- url: *(\S+)/).map { String($0.1) }.filter { $0.hasSuffix(".zip") }
    let file = files.first { $0.contains("arm64") } ?? files.first { $0.contains("universal") } ?? files.first
    let url = file.flatMap { URL(string: base + $0) }
    return Release(version: String(version), route: url.map { .download($0, sha256: nil, needsPassword: needsPassword) }, source: "Developer's GitHub release", page: URL(string: base)?.deletingLastPathComponent())
}

/// For an app without a developer to compare an update with. Patchino would download it and then always refuse it.
func routeByHand(download: URL, homepage: URL?, updatesItself: Bool) -> Route? {
    (gitHubReleasePage(download: download) ?? homepage).map(Route.website) ?? (updatesItself ? .openApp : nil)
}

func fetch(_ address: String) async throws -> Data {
    guard let url = URL(string: address) else { throw URLError(.badURL) }
    let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 30))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return data
}

func result<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await work()) } catch { return .failure(error) }
}
