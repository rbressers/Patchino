import Foundation

/// Finds the GitHub repository an app is released from, for apps no other source knows.
/// Lives for one check; what it learns is kept in UserDefaults because GitHub allows few anonymous requests.
actor GitHubFinder {
    private struct Limited: Error {}
    private var limited: Set<String> = []
    private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// The last answer about each repository.
    private let answers: URL

    init(answers: URL = .cachesDirectory.appending(path: "Patchino/GitHub"), load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }) {
        (self.answers, self.load) = (answers, load)
    }

    func release(for app: InstalledApp) async -> Release? {
        guard let installed = app.version.flatMap(Version.init), !app.bundleID.isEmpty else { return nil }
        // The installed version always has to be a release here, so a development build is never replaced.
        if app.isPatchino {
            guard let repo = gitHubRepo(bundleID: app.bundleID) else { return nil }
            return try? await release(of: repo, for: app, provenBy: installed)
        }
        guard installed.numbers.count > 1 else { return nil }
        var repos = UserDefaults.standard.dictionary(forKey: "gitHubRepos") as? [String: String] ?? [:]
        let misses = UserDefaults.standard.dictionary(forKey: "gitHubMisses") as? [String: Date] ?? [:]
        do {
            if let repo = repos[app.bundleID] { return try await release(of: repo, for: app, provenBy: nil) }
            if let miss = misses[app.bundleID], miss.timeIntervalSinceNow > -7 * 24 * 60 * 60 { return nil }

            var tried: Set<String> = []
            for find in [localCandidates, searchCandidates] {
                for repo in try await find(app) where tried.insert(repo.lowercased()).inserted {
                    guard let release = try await release(of: repo, for: app, provenBy: installed) else { continue }
                    // Read again: other apps were looked up in the meantime.
                    repos = UserDefaults.standard.dictionary(forKey: "gitHubRepos") as? [String: String] ?? [:]
                    repos[app.bundleID] = repo
                    UserDefaults.standard.set(repos, forKey: "gitHubRepos")
                    return release
                }
            }
            var newMisses = UserDefaults.standard.dictionary(forKey: "gitHubMisses") as? [String: Date] ?? [:]
            newMisses[app.bundleID] = Date()
            UserDefaults.standard.set(newMisses, forKey: "gitHubMisses")
        } catch {}  // Offline or out of requests: not a miss, the next check tries again.
        return nil
    }

    /// The newest release in the repository that Homebrew got the app from. The page, because Patchino most likely can't install it.
    func release(ofDisabled cask: Cask, for app: InstalledApp) async -> Release? {
        guard let repo = cask.url.flatMap(gitHubRepo(download:)), let known = Version(cask.version),
              let found = try? await release(of: repo, for: app, provenBy: known), let page = found.page else { return nil }
        return Release(version: found.version, route: .website(page), source: found.source, notes: found.notes, page: page)
    }

    private func localCandidates(_ app: InstalledApp) async throws -> [String] {
        let executable = Bundle(url: app.url)?.executableURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        return gitHubLinks(in: executable ?? Data(), named: app.name) + [gitHubRepo(bundleID: app.bundleID)].compactMap { $0 }
    }

    private func searchCandidates(_ app: InstalledApp) async throws -> [String] {
        struct Results: Decodable {
            struct Item: Decodable { let full_name: String }
            let items: [Item]
        }
        var url = URLComponents(string: "https://api.github.com/search/repositories")!
        url.queryItems = [URLQueryItem(name: "q", value: "\(app.name) in:name"), URLQueryItem(name: "per_page", value: "10")]
        guard let data = try await get(url.url!, quota: "search") else { return [] }
        return likelyRepos(try JSONDecoder().decode(Results.self, from: data).items.map(\.full_name), named: app.name)
    }

    private func release(of repo: String, for app: InstalledApp, provenBy installed: Version?) async throws -> Release? {
        let answer = answers.appending(path: repo.replacing("/", with: " ") + ".json")
        do {
            guard let data = try await get(URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=100")!, quota: "core"),
                  let release = try gitHubRelease(json: data, installed: installed, needsPassword: app.isOwnedByRoot) else { return nil }
            try? FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
            try? data.write(to: answer, options: .atomic)
            return release
        } catch {
            // An old answer can lack the installed version, so without a release it says nothing about the repository.
            guard let data = try? Data(contentsOf: answer),
                  let release = try? gitHubRelease(json: data, installed: installed, needsPassword: app.isOwnedByRoot) else { throw error }
            return release
        }
    }

    /// nil when GitHub doesn't know the address.
    private func get(_ url: URL, quota: String) async throws -> Data? {
        guard !limited.contains(quota) else { throw Limited() }
        let (data, response) = try await load(URLRequest(url: url, timeoutInterval: 30))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 403, 429:
            limited.insert(quota)
            throw Limited()
        case 404, 422, 451: return nil
        default: throw URLError(.badServerResponse)
        }
    }
}

/// The newest release. With `installed`, only if that version is one of the releases: a repository
/// that merely shares the app's name almost never passes this.
func gitHubRelease(json: Data, installed: Version?, needsPassword: Bool = false) throws -> Release? {
    struct Item: Decodable {
        struct Asset: Decodable { let name: String, browser_download_url: URL, digest: String? }
        let tag_name: String, html_url: URL, prerelease: Bool, published_at: String?, assets: [Asset], body: String?
    }
    var releases = try JSONDecoder().decode([Item].self, from: json).compactMap { item in Version(item.tag_name).map { ($0, item) } }
    if let installed {
        guard let (_, proof) = releases.first(where: { version, item in
            // Some developers only put the full version in the name of the file: "app-0.90.dmg" in release "0.9".
            version == installed || item.assets.contains { asset in
                macDownload([asset.name]) != nil && asset.name.matches(of: /\d+(?:\.\d+)+/).contains { Version(String($0.output)) == installed }
            }
        }) else { return nil }
        // An older release with a higher number was counted in another way: "0.65" came before "0.7", and "20180701" before "2026.08.02".
        if let date = proof.published_at { releases.removeAll { ($0.1.published_at ?? date) < date } }
    }
    guard let (_, newest) = releases.filter({ !$0.1.prerelease && $0.0.prerelease == nil }).max(by: { $0.0 < $1.0 }) else { return nil }

    var route = Route.website(newest.html_url)
    if let name = macDownload(newest.assets.map(\.name)), let asset = newest.assets.first(where: { $0.name == name }) {
        let checksum = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        route = .download(asset.browser_download_url, sha256: checksum, needsPassword: needsPassword || name.hasSuffix(".pkg"))
    }
    return Release(version: newest.tag_name.replacing(/^[^0-9]*(?=\d)/, with: ""), route: route, source: "Developer's GitHub release", notes: newest.body, page: newest.html_url)
}

/// "https://github.com/owner/repo/releases/download/v1/App.dmg" -> "owner/repo".
func gitHubRepo(download url: URL) -> String? {
    let parts = url.pathComponents
    return url.host() == "github.com" && parts.count > 3 ? "\(parts[1])/\(parts[2])" : nil
}

/// The page of the release that a download on GitHub belongs to.
func gitHubReleasePage(download: URL) -> URL? {
    guard let match = download.absoluteString.wholeMatch(of: /(https:\/\/github\.com\/[^\/]+\/[^\/]+\/releases)\/download\/([^\/]+)\/[^\/]+/) else { return nil }
    return URL(string: "\(match.1)/tag/\(match.2)")
}

func macDownload(_ names: [String]) -> String? {
    let usable = names.filter { name in
        let name = name.lowercased()
        guard name.hasSuffix(".dmg") || name.hasSuffix(".pkg") || name.hasSuffix(".zip") else { return false }
        if name.contains("universal") { return true }
        return name.replacing("darwin", with: "mac").firstMatch(of: /win|linux|android|ios|x64|x86|amd64|intel|dsym|source|src/) == nil
    }
    func score(_ name: String) -> Int {
        let name = name.lowercased()
        return (name.firstMatch(of: /arm64|aarch64|apple|silicon/) != nil ? 4 : 0) + (name.firstMatch(of: /mac|darwin|osx/) != nil ? 2 : 0) + (name.hasSuffix(".dmg") ? 1 : 0)
    }
    return usable.max { score($0) < score($1) }
}

/// "com.garethgeorge.backrest" -> "garethgeorge/backrest", "io.github.owner.app" -> "owner/app".
func gitHubRepo(bundleID: String) -> String? {
    var parts = bundleID.split(separator: ".").dropFirst()
    if parts.first?.lowercased() == "github" { parts = parts.dropFirst() }
    guard parts.count > 1, let owner = parts.first, let repo = parts.last,
          "\(owner)/\(repo)".wholeMatch(of: /[A-Za-z0-9-]+\/[A-Za-z0-9_-]+/) != nil else { return nil }
    return "\(owner)/\(repo)"
}

/// The three most likely repositories of an app, best first: the owner has its name, the repository has its name, or
/// starts with it ("picmal-releases", but not "BraveOriginFree" for Brave Origin).
func likelyRepos(_ repos: [String], named name: String) -> [String] {
    func rank(_ repo: String) -> Int? {
        let parts = repo.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        let words = parts[1].split { "-_.".contains($0) }
        if simplified(parts[0]) == simplified(name) { return 0 }
        if simplified(parts[1]) == simplified(name) { return 1 }
        return words.indices.contains { simplified(words[...$0].joined()) == simplified(name) } ? 2 : nil
    }
    return Array((0...2).flatMap { wanted in repos.filter { rank($0) == wanted } }.prefix(3))
}

/// Repositories linked from the app's own code that carry its name; the others are its dependencies.
func gitHubLinks(in data: Data, named name: String) -> [String] {
    let marker = Data("github.com/".utf8)
    var links: [String] = [], position = data.startIndex
    while let hit = data.range(of: marker, in: position..<data.endIndex) {
        position = hit.upperBound
        let text = String(decoding: data[position...].prefix(140), as: UTF8.self)
        guard let match = text.prefixMatch(of: /([A-Za-z0-9-]+)\/([A-Za-z0-9._-]+)/) else { continue }
        let repo = match.2.hasSuffix(".git") ? match.2.dropLast(4) : match.2
        let link = "\(match.1)/\(repo)"
        if simplified(String(repo)) == simplified(name), !links.contains(link) { links.append(link) }
    }
    return links
}

/// "Background Music" == "BackgroundMusic", "draw.io" == "drawio-desktop".
private func simplified(_ name: String) -> String {
    let plain = name.lowercased().filter { $0.isLetter || $0.isNumber }
    let short = plain.replacing(/(macos|desktop|osx|mac|app)$/, with: "")
    return short.isEmpty ? plain : short
}
