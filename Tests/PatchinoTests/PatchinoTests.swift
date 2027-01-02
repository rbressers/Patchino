import Foundation
import Testing
@testable import Patchino

@Test(arguments: [
    // latest, installed, build, expected
    ("162.0.2", "146.0.1", nil, true),
    ("3.7", "3.7.0", nil, false),
    ("1.10", "1.9", nil, true),
    ("0.3.5", "0.4.0-beta.6", nil, false),
    ("0.4.0", "0.4.0-beta.6", nil, true),
    ("5.4.2", "2.2.3", "5200", true),
    ("3.3.4,5118", "3.3.4", "4351", false),
    ("16.118.26121929", "16.118.1", "16.118.26121929", false),
    ("16.119.27010100", "16.118.1", "16.118.26121929", true),
    ("90.0-82050,vHb", "17.2.4", "90.0.81181", true),
    ("90.0-82050,vHb", "17.2.4", "90.0.82050", false),
    ("26.228.1122.0003", "26.228.1122", "26228.1122.0003", false),
    ("6.0.3-20260619", "6.0.3 (build 20260619)", "6.0.3.20260619", false),
    ("X11-2.6.3", "2.7.11", nil, false),
    ("XQuartz-2.8.2", "2.7.11", nil, true),
    ("latest", "1.0", nil, nil),
] as [(String, String, String?, Bool?)])
func comparesVersions(latest: String, installed: String, build: String?, expected: Bool?) {
    #expect(isUpdate(latest: latest, installed: installed, build: build) == expected)
}

@Test func matchesCasks() throws {
    let catalog = try CaskCatalog(json: Data("""
    [{"token":"telegram","version":"13","name":["Telegram for macOS"],"artifacts":[{"app":["Telegram.app"],"target":"/Applications/Telegram.app"}]},
     {"token":"telegram-desktop","version":"7","name":["Telegram Desktop"],"artifacts":[{"app":["Telegram.app",{"target":"Telegram Desktop.app"}],"target":"/Applications/Telegram Desktop.app"}]},
     {"token":"office","version":"16","name":["Microsoft Office"],"artifacts":[{"uninstall":[{"delete":["/Applications/Microsoft Excel.app"]}]}]},
     {"token":"microsoft-excel","version":"16","name":["Microsoft Excel"],"artifacts":[{"zap":[{"trash":["~/Library/Preferences/com.microsoft.Excel.plist"]}]}]},
     {"token":"zoom","version":"7","name":["Zoom"],"artifacts":[{"uninstall":[{"delete":["/Applications/zoom.us.app"]}]}]},
     {"token":"bitcoin-core","version":"32","name":["Bitcoin Core"],"artifacts":[{"app":["Bitcoin-Qt.app",{"target":"Bitcoin Core.app"}],"target":"/Applications/Bitcoin Core.app"}]},
     {"token":"eclipse-java","version":"4","name":["Eclipse for Java"],"artifacts":[{"app":["Eclipse.app",{"target":"Eclipse Java.app"}],"target":"/Applications/Eclipse Java.app"}]},
     {"token":"eclipse-php","version":"4","name":["Eclipse for PHP"],"artifacts":[{"app":["Eclipse.app",{"target":"Eclipse PHP.app"}],"target":"/Applications/Eclipse PHP.app"}]},
     {"token":"hermes-desktop","version":"1.1","name":["Hermes Agent Desktop"],"artifacts":[{"app":["Hermes Agent.app"],"target":"/Applications/Hermes Agent.app"},{"zap":[{"trash":["~/Library/Preferences/com.nousresearch.hermes.plist"]}]}]}]
    """.utf8))
    #expect(catalog.cask(appFile: "Telegram.app", bundleID: "")?.token == "telegram")
    #expect(catalog.cask(appFile: "Telegram Desktop.app", bundleID: "")?.token == "telegram-desktop")
    #expect(catalog.cask(appFile: "Bitcoin Core.app", bundleID: "")?.token == "bitcoin-core")
    #expect(catalog.cask(appFile: "Bitcoin-Qt.app", bundleID: "")?.token == "bitcoin-core")
    #expect(catalog.cask(appFile: "Eclipse.app", bundleID: "") == nil)
    #expect(catalog.cask(appFile: "Microsoft Excel.app", bundleID: "com.microsoft.Excel")?.token == "microsoft-excel")
    #expect(catalog.cask(appFile: "zoom.us.app", bundleID: "us.zoom.xos")?.token == "zoom")
    #expect(catalog.cask(appFile: "Hermes.app", bundleID: "com.nousresearch.hermes") == nil)
    #expect(catalog.cask(appFile: "Unknown.app", bundleID: "com.example.unknown") == nil)
}

@Test func findsAppsThatWereReplacedInTheAppStore() throws {
    func app(_ name: String, _ bundleID: String) throws -> InstalledApp {
        let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString)/\(name).app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "14.5"] as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
        return try #require(InstalledApp(url: app))
    }
    let old = try app("Keynote", "com.apple.iWork.Keynote"), new = try app("Keynote Creator Studio", "com.apple.Keynote"), other = try app("Slides", "com.apple.iWork.Keynote")
    defer { for app in [old, new, other] { try? FileManager.default.removeItem(at: app.url.deletingLastPathComponent()) } }
    let json = Data("""
    {"results":[{"bundleId":"com.apple.Keynote","version":"16.0","trackName":"Keynote: Design Presentations","trackViewUrl":"https://apps.apple.com/app/id1","minimumOsVersion":"26.0"}]}
    """.utf8)
    func latest(_ apps: [InstalledApp], macOS: String = "26.1") throws -> [String: String] {
        try appStoreReleases(json: json, for: apps, macOS: Version(macOS)!).mapValues(\.version)
    }
    #expect(try latest([old]) == ["com.apple.iWork.Keynote": "16.0"])
    #expect(try latest([old, new]) == ["com.apple.Keynote": "16.0"])  // already has the successor
    #expect(try latest([old], macOS: "15.7").isEmpty)
    #expect(try latest([other]).isEmpty)
    #expect(shortened("com.apple.Keynote") == nil)
}

@Test func readsSparkleFeed() throws {
    let feed = """
    <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
    <item><enclosure url="a" sparkle:version="30" sparkle:shortVersionString="XQuartz-2.8.2_beta4"/></item>
    <item><enclosure url="b" sparkle:version="31" sparkle:shortVersionString="XQuartz-2.8.2"/></item>
    <item><sparkle:version>29</sparkle:version><sparkle:shortVersionString>2.8.1</sparkle:shortVersionString></item>
    <item><sparkle:channel>beta</sparkle:channel><sparkle:shortVersionString>3.0</sparkle:shortVersionString></item>
    </channel></rss>
    """
    let release = try #require(try sparkleRelease(appcast: Data(feed.utf8)))
    #expect(release.version == "XQuartz-2.8.2")
    guard case .download(let url, nil, false) = release.route else { Issue.record("no download"); return }
    #expect(url.absoluteString == "b")
}

@Test func readsElectronFiles() {
    #expect(gitHubRepo(updateConfig: "owner: stablyai\nrepo: orca\nprovider: github\n") == "stablyai/orca")
    #expect(gitHubRepo(updateConfig: "provider: generic\nurl: https://example.com\n") == nil)
    let manifest = "version: 1.4.2\nfiles:\n  - url: a-mac.zip\n  - url: a-arm64.dmg\n  - url: a-arm64-mac.zip\n"
    let release = electronRelease(manifest: Data(manifest.utf8), base: "https://x/")
    #expect(release?.version == "1.4.2")
    guard case .download(let url, nil, false) = release?.route else { Issue.record("no download"); return }
    #expect(url.absoluteString == "https://x/a-arm64-mac.zip")
}

@Test func onlyOffersWhatRunsOnThisMacOS() throws {
    let json = Data("""
    [{"token":"a","version":"2","name":["A"],"url":"https://x/new","sha256":"1","artifacts":[{"app":["A.app"]}],"depends_on":{"macos":{">=":["26"]}},
      "variations":{"sequoia":{"version":"0"},"arm64_sequoia":{"version":"1","url":"https://x/old","sha256":"2","depends_on":{"macos":{">=":["13"]}}}}},
     {"token":"b","version":"1","name":["B"],"artifacts":[{"app":["B.app"]}],"depends_on":{"macos":{">=":["26"]}}},
     {"token":"c","version":"1","name":["C"],"artifacts":[{"app":["C.app"]}],"depends_on":{"macos":{"==":["15","26"]}}}]
    """.utf8)
    func cask(_ name: String, _ macOS: String) throws -> Cask {
        try #require(try CaskCatalog(json: json, macOS: Version(macOS)!).cask(appFile: "\(name).app", bundleID: ""))
    }
    let new = try cask("A", "26.1"), old = try cask("A", "15.6")
    #expect(new.version == "2" && new.url?.absoluteString == "https://x/new" && new.sha256 == "1" && new.runsHere)
    #expect(old.version == "1" && old.url?.absoluteString == "https://x/old" && old.sha256 == "2" && old.runsHere)
    #expect(try cask("B", "26").runsHere && !cask("B", "15.6").runsHere)
    #expect(try cask("C", "26.2").runsHere && !cask("C", "27").runsHere)

    let feed = Data("""
    <rss xmlns:sparkle="x"><channel>
    <item><sparkle:shortVersionString>2</sparkle:shortVersionString><sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion></item>
    <item><sparkle:shortVersionString>1</sparkle:shortVersionString><sparkle:minimumSystemVersion>13</sparkle:minimumSystemVersion></item>
    </channel></rss>
    """.utf8)
    #expect(try sparkleRelease(appcast: feed, macOS: Version("26")!)?.version == "2")
    #expect(try sparkleRelease(appcast: feed, macOS: Version("15.6")!)?.version == "1")

    let calculator = URL(filePath: "/System/Applications/Calculator.app")
    try requireMacOS(for: calculator)
    #expect(throws: InstallError.self) { try requireMacOS(Version("10.15")!, for: calculator) }
}

@Test func onlyAcceptsTheSameDeveloper() throws {
    let calculator = URL(filePath: "/System/Applications/Calculator.app"), chess = URL(filePath: "/System/Applications/Chess.app")
    try requireSameDeveloper(calculator, as: calculator)
    #expect(throws: InstallError.self) { try requireSameDeveloper(chess, as: calculator) }
}

/// Such an app would accept every update.
@Test func distrustsAnInstalledAppWithoutADeveloper() async throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).app")
    defer { try? FileManager.default.removeItem(at: app) }
    try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: app.appending(path: "Contents/MacOS/Anyone"))
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Anyone", "CFBundleIdentifier": "org.example.anyone"], format: .xml, options: 0)
        .write(to: app.appending(path: "Contents/Info.plist"))
    try await run("/usr/bin/codesign", ["--force", "--sign", "-", "-r=designated => always", app.path])
    #expect(throws: InstallError.self) { try requireSameDeveloper(URL(filePath: "/System/Applications/Chess.app"), as: app) }
    #expect(!hasVerifiableDeveloper(app))
    try FileManager.default.removeItem(at: app.appending(path: "Contents/_CodeSignature"))
    try await run("/usr/bin/codesign", ["--remove-signature", app.path])
    #expect(!hasVerifiableDeveloper(app))
    #expect(hasVerifiableDeveloper(URL(filePath: "/System/Applications/Chess.app")))
}

@Test func leadsToAPageWhenAnUpdateCannotBeChecked() throws {
    let gitHub = try #require(URL(string: "https://github.com/a/b/releases/download/v2/b.dmg")), other = try #require(URL(string: "https://example.com/b.dmg")), home = try #require(URL(string: "https://example.com/"))
    func page(_ download: URL, _ homepage: URL?) -> String? {
        guard case .website(let page) = routeByHand(download: download, homepage: homepage, updatesItself: true) else { return nil }
        return page.absoluteString
    }
    #expect(page(gitHub, home) == "https://github.com/a/b/releases/tag/v2")
    #expect(page(other, home) == "https://example.com/")
    guard case .openApp = routeByHand(download: other, homepage: nil, updatesItself: true) else { Issue.record("does not open the app"); return }
    #expect(routeByHand(download: other, homepage: nil, updatesItself: false) == nil)
}

/// The unsigned app inside is refused, but only after it was found.
@Test func findsTheAppInADiskImageAlsoInsideAZip() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "source/Test.app"), image = folder.appending(path: "Test.dmg"), zip = folder.appending(path: "Test.zip")
    try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.image", "CFBundleShortVersionString": "1.0"], format: .xml, options: 0)
        .write(to: url.appending(path: "Contents/Info.plist"))
    let app = try #require(InstalledApp(url: url))
    // Starts with zeros, which tar takes for an empty archive.
    try await run("/usr/bin/hdiutil", ["create", "-srcfolder", url.deletingLastPathComponent().path, "-fs", "HFS+", "-layout", "NONE", "-format", "UDRW", image.path])
    try await run("/usr/bin/tar", ["-tf", image.path])
    try await run("/usr/bin/ditto", ["-ck", image.path, zip.path])
    for file in [image, zip] {
        let error = await #expect(throws: InstallError.self) { try await install(from: file, over: app, staging: folder) }
        #expect(error?.errorDescription == "Could not verify that the update is from the same developer")
    }
}

@Test func showsTheLastLineOfAnError() {
    #expect(shellError("0:41: execution error: installer: Package name is X\rinstaller: No space left on device (1)") == "installer: No space left on device")
    #expect(shellError("Canceled") == "Canceled")
}

/// The commands that normally run as administrator, here as the user and with another work folder.
@Suite struct WorksAsAdministrator {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Patchino's \"test\" \(UUID().uuidString)")
    private var work: URL { folder.appending(path: "work") }
    private var app: URL { folder.appending(path: "It's.app") }
    private var new: URL { folder.appending(path: "new.app") }
    private var trash: URL { folder.appending(path: "Trash.app") }
    private let refused = "Could not verify that the update is from the same developer"

    init() throws {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for (app, text) in [(app, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: app.appending(path: "text"))
        }
    }

    private func text(_ app: URL) -> String? { try? String(contentsOf: app.appending(path: "text"), encoding: .utf8) }
    private var leftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? [] }
    private func shell(_ commands: String) async throws { try await run("/usr/bin/env", ["-i", "/bin/sh", "-c", inPrivateFolder(commands, workFolder: work.path)]) }
    private func replace(before: String = "", check: String = "true") async throws {
        try await shell(copyCommand(await packed(new)) + before + replaceCommand(app, trash: trash, check: check))
    }

    @Test func replacesTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A program that would run as root for everyone, in a folder that only its maker can open.
        let program = app.appending(path: "text").path
        try await run("/bin/chmod", ["6777", new.appending(path: "text").path])
        try await run("/bin/chmod", ["+a", "everyone allow write", new.appending(path: "text").path])
        try await run("/bin/ln", ["-s", "text", new.appending(path: "link").path])
        try await run("/bin/chmod", ["-h", "+a", "everyone allow delete", new.appending(path: "link").path])
        try await run("/bin/chmod", ["700", new.path])
        close(creat(new.path + "/caf\u{e9}", 0o644))
        try await replace()
        #expect(text(app) == "new" && text(trash) == "old" && leftovers.isEmpty)
        #expect(try await run("/bin/ls", ["-l", program]).hasPrefix("-rwxr-xr-x"))
        #expect(try await !run("/bin/ls", ["-le", app.path]).contains("everyone"))
        #expect(try await run("/bin/ls", ["-ld", app.path]).hasPrefix("drwxr-xr-x"))
        // Compared as bytes: a signature sees the difference between "é" and "e" with an accent, a String doesn't.
        #expect(try await run("/bin/ls", [app.path]).utf8.split(separator: 10).contains { $0.elementsEqual("caf\u{e9}".utf8) })
    }

    @Test func refusesASwappedUpdate() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let checked = try await copyCommand(packed(new)), chess = URL(filePath: "/System/Applications/Chess.app")
        try Data("other".utf8).write(to: new.appending(path: "text"))
        _ = try await packed(new)
        await #expect { try await shell(checked + replaceCommand(app, trash: trash, check: "true")) } throws: { $0.localizedDescription == refused }
        await #expect { try await replace(check: try appCheck(as: chess)) } throws: { $0.localizedDescription == refused }
        // A link leads to files that can still change.
        try FileManager.default.moveItem(at: new, to: folder.appending(path: "elsewhere"))
        try FileManager.default.createSymbolicLink(at: new, withDestinationURL: folder.appending(path: "elsewhere"))
        await #expect { try await replace() } throws: { $0.localizedDescription == refused }
        #expect(text(app) == "old" && text(trash) == nil && leftovers.isEmpty)
    }

    @Test func confinesTheUnpacking() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(replaceCommand(app, trash: trash, check: "true").contains("\nconfined tar "))
        try await shell("confined touch \"$work/new.app\"")
        for command in ["touch \"$work/../outside\"", "chmod 777 \"$work/..\"", "ln \"$work/../../new.app/text\" \"$work/new.app\""] {
            await #expect(throws: InstallError.self) { try await shell("confined " + command) }
        }
        #expect(leftovers.isEmpty)
    }

    @Test func refusesASwappedPackage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = folder.appending(path: "update.pkg"), installed = "echo installed > \"$work/../installed\""
        try Data("xar!".utf8).write(to: package)
        for sha256 in [nil, String(repeating: "0", count: 64)] {
            await #expect { try await shell(copyCommand(package, sha256: sha256) + installPackageCommand(team: "ABC", install: installed)) } throws: { $0.localizedDescription == refused }
        }
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "installed").path) && leftovers.isEmpty)
    }

    @Test func neverLosesTheOldApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // The new app can't be placed: the old one goes back.
        await #expect(throws: InstallError.self) { try await replace(before: "rename() { case $1 in */new.app) false ;; *) mv \"$1\" \"$2\" ;; esac; }\n") }
        #expect(text(app) == "old" && text(trash) == nil && leftovers.isEmpty)
        // Neither can the old one: it stays in the private folder.
        await #expect(throws: InstallError.self) { try await replace(before: "rename() { case $2 in */old.app) mv \"$1\" \"$2\" ;; *) false ;; esac; }\n") }
        #expect(leftovers.count == 1 && text(work.appending(path: "\(leftovers.first ?? "")/old.app")) == "old")
    }

    @Test func leavesSomethingElseInItsPlaceAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.removeItem(at: app)
        try FileManager.default.createSymbolicLink(at: app, withDestinationURL: new)
        await #expect(throws: InstallError.self) { try await replace() }
        await #expect(throws: InstallError.self) { try await shell(uninstallCommand(app, trash: trash)) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: app.path) == new.path && leftovers.isEmpty)
    }

    @Test func uninstalls() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try await shell(uninstallCommand(app, trash: trash))
        #expect(text(app) == nil && text(trash) == "old" && leftovers.isEmpty)
        // A Trash on another volume, or none at all.
        await #expect(throws: InstallError.self) { try await shell(uninstallCommand(new, trash: folder.appending(path: "missing/Trash.app"))) }
        #expect(text(new) == "new" && leftovers.isEmpty)
    }
}

@Test func readsWhoSignedAPackage() {
    func signature(_ signer: String, file: String = "update.pkg") -> String {
        """
        Package "\(file)":
           Status: signed by a developer certificate issued by Apple for distribution
           Certificate Chain:
            1. \(signer)
               Expires: 2030-02-15 20:04:50 +0000
            2. Developer ID Certification Authority

        """
    }
    #expect(isInstaller(signature: signature("Developer ID Installer: Zoom, Inc. (BJ4HAAB9B3)"), from: "BJ4HAAB9B3"))
    #expect(!isInstaller(signature: signature("Developer ID Installer: Other (8UT4NVUACP)"), from: "BJ4HAAB9B3"))
    #expect(!isInstaller(signature: signature("Developer ID Installer: (BJ4HAAB9B3) (8UT4NVUACP)"), from: "BJ4HAAB9B3"))
    #expect(!isInstaller(signature: signature("Developer ID Installer: Other (8UT4NVUACP)", file: "Developer ID Installer: Zoom (BJ4HAAB9B3)"), from: "BJ4HAAB9B3"))
    #expect(!isInstaller(signature: signature("Developer ID Application: Zoom, Inc. (BJ4HAAB9B3)"), from: "BJ4HAAB9B3"))
    #expect(!isInstaller(signature: "Package \"update.pkg\":\n   Status: no signature\n", from: "BJ4HAAB9B3"))
}

@Test func removesAppToTrash() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let app = folder.appending(path: "PatchinoTest-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let trashed = try #require(try moveToTrash(app))
    #expect(!FileManager.default.fileExists(atPath: app.path))
    #expect(FileManager.default.fileExists(atPath: trashed.path))
    try FileManager.default.removeItem(at: trashed)
}

@Test func putsTheOldAppBackWhenReplacingFails() throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: app.appending(path: "file"))
    defer { try? FileManager.default.removeItem(at: app) }
    #expect(throws: (any Error).self) { try swap(app, with: app.deletingLastPathComponent().appending(path: "missing-\(UUID().uuidString).app")) }
    #expect(try Data(contentsOf: app.appending(path: "file")) == Data("old".utf8))
}

@Test func seesProtectedAppsWithoutChangingThem() throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString).app")
    let plist = app.appending(path: "Contents/Info.plist")
    try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("original".utf8).write(to: plist)
    defer {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: plist.path)
        try? FileManager.default.removeItem(at: app)
    }
    #expect(!isProtected(app))
    #expect(try Data(contentsOf: plist) == Data("original".utf8))
    // Locked files fail the same way as files behind App Management.
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: plist.path)
    #expect(isProtected(app))
}

@Test func onlyTrustsRepositoriesThatReleasedTheInstalledVersion() throws {
    let json = Data("""
    [{"tag_name":"v2.0-beta1","html_url":"https://x/b","prerelease":true,"assets":[]},
     {"tag_name":"v1.10.0","html_url":"https://x/r","prerelease":false,"assets":[
        {"name":"App-windows-arm64.zip","browser_download_url":"https://x/w","digest":null},
        {"name":"App-macOS-arm64.app.zip","browser_download_url":"https://x/m","digest":"sha256:abc"}]},
     {"tag_name":"v1.9.0","html_url":"https://x/o","prerelease":false,"assets":[]}]
    """.utf8)
    #expect(try gitHubRelease(json: json, installed: Version("7.3")) == nil)
    let release = try #require(try gitHubRelease(json: json, installed: Version("1.9")))
    #expect(release.version == "1.10.0")
    guard case .download(let url, "abc", false) = release.route else { Issue.record("no download"); return }
    #expect(url.absoluteString == "https://x/m")
}

@Test func ignoresOlderReleasesThatCountInAnotherWay() throws {
    let json = Data("""
    [{"tag_name":"v0.7","html_url":"https://x/new","prerelease":false,"published_at":"2021-11-01T00:00:00Z","assets":[]},
     {"tag_name":"v0.65","html_url":"https://x/old","prerelease":false,"published_at":"2021-09-01T00:00:00Z","assets":[]}]
    """.utf8)
    #expect(try gitHubRelease(json: json, installed: Version("0.7"))?.version == "0.7")
    #expect(try gitHubRelease(json: json, installed: Version("0.65"))?.version == "0.65")
}

@Test func distrustsTheVersionOfADisabledCask() throws {
    let app = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app")))  // Chess is at 3.x
    func release(_ version: String, _ state: String) throws -> Release? {
        let catalog = try CaskCatalog(json: Data("""
        [{"token":"chess","version":"\(version)","url":"https://github.com/owner/chess/releases/download/v1/Chess.dmg","homepage":"https://x/","artifacts":[{"app":["Chess.app"]}]\(state)}]
        """.utf8))
        return caskRelease(try #require(catalog.cask(for: app)), for: app, homebrewToken: "chess", microsoftID: nil)
    }
    let disabled = #","disabled":true,"disable_reason":"fails_gatekeeper_check""#
    guard case .homebrew = try release("1.0", "")?.route else { Issue.record("not from Homebrew"); return }
    #expect(try release("1.0", disabled) == nil)
    #expect(try release("1.0", #","disabled":true,"disable_reason":"discontinued""#)?.version == "1.0")
    guard case .website(let page) = try release("999", disabled)?.route else { Issue.record("no page"); return }
    #expect(page.absoluteString == "https://github.com/owner/chess/releases/tag/v1")
}

@Test func keepsTheLastAnswerWhenGitHubRefuses() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app")))
    func latest(_ version: String, in repo: String = "owner/chess", status: Int, json: String = "[]") async throws -> String? {
        let catalog = try CaskCatalog(json: Data(#"[{"token":"chess","version":"\#(version)","url":"https://github.com/\#(repo)/releases/download/v1/Chess.dmg","artifacts":[{"app":["Chess.app"]}]}]"#.utf8))
        // Every check has its own finder.
        let finder = GitHubFinder(answers: folder) { (Data(json.utf8), HTTPURLResponse(url: $0.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
        return await finder.release(ofDisabled: try #require(catalog.cask(for: app)), for: app)?.version
    }
    let json = #"[{"tag_name":"v2.0","html_url":"https://x/2","prerelease":false,"assets":[]},{"tag_name":"v1.0","html_url":"https://x/1","prerelease":false,"assets":[]}]"#
    #expect(try await latest("1.0", status: 403) == nil)
    #expect(try await latest("1.0", status: 200, json: json) == "2.0")
    #expect(try await latest("1.0", status: 403) == "2.0")
    #expect(try await latest("1.0", status: 500) == "2.0")
    // Not for a version that the old answer doesn't have, or for another repository.
    #expect(try await latest("3.0", status: 403) == nil)
    #expect(try await latest("1.0", in: "other/chess", status: 403) == nil)
    // The repository is gone.
    #expect(try await latest("1.0", status: 404) == nil)
}

@Test func recognizesTheInstalledVersionInAFileName() throws {
    let json = Data("""
    [{"tag_name":"0.100","html_url":"https://x/r","prerelease":false,"assets":[]},
     {"tag_name":"0.9","html_url":"https://x/o","prerelease":false,"assets":[
        {"name":"app-0.90.r7758.dmg","browser_download_url":"https://x/m","digest":null},
        {"name":"app-0.91-win64.zip","browser_download_url":"https://x/w","digest":null}]}]
    """.utf8)
    #expect(try gitHubRelease(json: json, installed: Version("0.90 r7758"))?.version == "0.100")
    #expect(try gitHubRelease(json: json, installed: Version("0.91")) == nil)
}

@Test func findsRepositoryCandidates() {
    #expect(gitHubRepo(download: URL(string: "https://github.com/owner/app/releases/download/v1/App.dmg")!) == "owner/app")
    #expect(gitHubRepo(download: URL(string: "https://example.com/owner/app/App.dmg")!) == nil)
    #expect(gitHubRepo(bundleID: "com.garethgeorge.backrest") == "garethgeorge/backrest")
    #expect(gitHubRepo(bundleID: "io.github.owner.app") == "owner/app")
    #expect(gitHubRepo(bundleID: "com.single") == nil)
    let found = ["fork/qelectrotech", "someone/qelectrotech-symbols", "other/qelectrotechfree", "qelectrotech/qelectrotech-source-mirror", "a/b-qelectrotech", "third/qelectrotech"]
    #expect(likelyRepos(found, named: "QElectroTech") == ["qelectrotech/qelectrotech-source-mirror", "fork/qelectrotech", "third/qelectrotech"])
    #expect(likelyRepos(["a/background-music-releases", "b/BackgroundMusicFree"], named: "Background Music") == ["a/background-music-releases"])
    let code = Data("x\0https://github.com/lib/other\0https://github.com/kyleneideck/BackgroundMusic/issues\0".utf8)
    #expect(gitHubLinks(in: code, named: "Background Music") == ["kyleneideck/BackgroundMusic"])
}

@Test func picksTheMacDownload() {
    #expect(macDownload(["a-darwin-x64.zip", "a-darwin-arm64.zip", "a-win.zip"]) == "a-darwin-arm64.zip")
    #expect(macDownload(["LidAngleSensor.zip"]) == "LidAngleSensor.zip")
    #expect(macDownload(["a.exe", "a-linux.zip", "a.tar.gz"]) == nil)
}

@Test func noticesChangesInAFolder() async throws {
    // FSEvents only knows the real path.
    let folder = URL(filePath: "/private/tmp/PatchinoTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appending(path: "App.app/Contents"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let noticed = Task { for await _ in changes(in: [folder]) { return true }; return false }
    let timeout = Task { try await Task.sleep(for: .seconds(20)); noticed.cancel() }
    try await Task.sleep(for: .milliseconds(500))
    try Data("new".utf8).write(to: folder.appending(path: "App.app/Contents/Info.plist"))
    #expect(await noticed.value)
    timeout.cancel()
}

@Test func opensNothingButPages() throws {
    let app = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app")))
    func page(_ page: String?, _ route: Route? = nil) -> String? {
        AppRow(app: app, release: Release(version: "1.0", route: route, source: "", page: page.flatMap(URL.init(string:))), selfUpdating: false).page?.absoluteString
    }
    #expect(page("https://example.com/") == "https://example.com/")
    #expect(page("file:///System/Applications/Chess.app") == nil)
    #expect(page("ssh://example.com") == nil)
    #expect(page("notes.html") == nil)
    #expect(page("https://apps.apple.com/app/id1", .appStore(try #require(URL(string: "macappstore://apps.apple.com/app/id1")))) == "macappstore://apps.apple.com/app/id1")
    #expect(AppRow(app: app, release: nil, selfUpdating: false).page == nil)
}

@Test func findsAppsForIntelProcessors() async throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString).app"), code = app.appending(path: "Contents/MacOS/App")
    defer { try? FileManager.default.removeItem(at: app) }
    try FileManager.default.createDirectory(at: code.deletingLastPathComponent(), withIntermediateDirectories: true)
    try (["CFBundleExecutable": "App", "CFBundleIdentifier": "org.example.app"] as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
    #expect(InstalledApp(url: app)?.isIntelOnly == false)  // no code at all
    try await run("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", code.path])
    #expect(InstalledApp(url: app)?.isIntelOnly == true)
    // An update for both kinds of processors.
    try FileManager.default.removeItem(at: code)
    try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: code)
    #expect(InstalledApp(url: app)?.isIntelOnly == false)
}

@Test func keepsAnUpdatedAppInPlace() throws {
    let app = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Calculator.app")))
    var row = AppRow(app: app, release: nil, selfUpdating: false)
    row.status = .current
    #expect(!Filter.updates.includes(row))
    row.wasJustUpdated = true
    #expect(Filter.updates.includes(row))
    #expect(row.order == .update)
    #expect(row.latest == "Updated")
}

@MainActor @Test func skipsWaitingUpdatesWhenQuitting() async throws {
    let app = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Calculator.app")))
    let unreachable = Route.download(URL(string: "https://localhost:1/x.zip")!, sha256: nil, needsPassword: false)
    let row = AppRow(app: app, release: Release(version: "999", route: unreachable, source: ""), selfUpdating: false)
    let model = UpdateModel()
    model.isQuitting = true
    await model.update([row])
    #expect(model.installing.isEmpty && model.errors.isEmpty)
    model.isQuitting = false
    await model.update([row])
    #expect(model.installing.isEmpty && model.errors[row.id] != nil)
}

@Test func knowsWhenToCheck() throws {
    let calculator = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Calculator.app")))
    let chess = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app")))
    let now = Date(), hour = 3600.0
    #expect(needsCheck(lastCheck: nil, now: now, known: [chess], installed: [chess]))
    #expect(!needsCheck(lastCheck: now - 11 * hour, now: now, known: [chess, calculator], installed: [calculator, chess]))
    #expect(needsCheck(lastCheck: now - 13 * hour, now: now, known: [chess], installed: [chess]))
    #expect(needsCheck(lastCheck: now - hour, now: now, known: [chess], installed: [chess, calculator]))
    #expect(needsCheck(lastCheck: now - hour, now: now, known: [chess, calculator], installed: [chess]))
}

@Test func knowsWhenAVersionHasSettled() {
    let now = Date(), day = 24 * 3600.0
    #expect(!isSettled("2.0", seen: [:], now: now))
    #expect(!isSettled("2.0", seen: ["2.0": now - 2 * day], now: now))
    #expect(isSettled("2.0", seen: ["2.0": now - 3 * day], now: now))
    // A new version every day.
    #expect(!isSettled("2.6", seen: ["2.0": now - 6 * day, "2.6": now], now: now))
    #expect(isSettled("2.7", seen: ["2.0": now - 7 * day, "2.7": now], now: now))
}

@MainActor @Test func retriesAFailedCheckAndKeepsTheList() async {
    actor Source {
        var calls = 0
        func check() -> CheckResult {
            calls += 1
            let rows = InstalledApp.scan().map { AppRow(app: $0, release: nil, selfUpdating: false) }
            return calls == 2 ? CheckResult(rows: [], isComplete: false) : CheckResult(rows: rows, isComplete: true)
        }
    }
    let source = Source()
    let model = UpdateModel { await source.check() }
    await model.refresh()
    let count = model.rows.count
    await model.refresh()  // nothing changed, so no new check
    #expect(await source.calls == 1)
    await model.check()  // offline
    #expect(model.lastCheckFailed && model.rows.count == count)
    await model.refresh()  // due again right away
    #expect(await source.calls == 3)
    #expect(!model.lastCheckFailed)
}

@Test func findsAppsByName() throws {
    let row = AppRow(app: try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app"))), release: nil, selfUpdating: false)
    #expect(["", "Chess", "hes", "CHÉSS"].allSatisfy(row.matches))
    #expect(!row.matches("chest"))
}

@Test func describesUpdates() {
    let blender = (name: "Blender", version: "5.3.1"), zettlr = (name: "Zettlr", version: "4.11.1")
    let failure = (name: "Zettlr", reason: "Download failed")
    #expect(updateMessage(updated: [], failed: [], new: []) == nil)
    #expect(updateMessage(updated: [blender], failed: [], new: []) == Message(title: "Blender was updated", body: "Blender 5.3.1"))
    #expect(updateMessage(updated: [blender, zettlr], failed: [], new: [])?.title == "Blender and Zettlr were updated")
    #expect(updateMessage(updated: [blender, zettlr, blender, zettlr], failed: [], new: [])?.title == "4 apps were updated")
    #expect(updateMessage(updated: [blender], failed: [failure], new: []) == Message(title: "Zettlr could not be updated", body: "Zettlr: Download failed\nUpdated: Blender 5.3.1"))
    #expect(updateMessage(updated: [], failed: [], new: [blender]) == Message(title: "New version of Blender", body: "Blender 5.3.1"))
    #expect(updateMessage(updated: [], failed: [], new: [blender, zettlr]) == Message(title: "New versions of Blender and Zettlr", body: "Blender 5.3.1, Zettlr 4.11.1"))
    #expect(updateMessage(updated: [], failed: [], new: [blender, zettlr, blender, zettlr])?.title == "4 new versions")
    #expect(updateMessage(updated: [zettlr], failed: [], new: [blender]) == Message(title: "Zettlr was updated", body: "Zettlr 4.11.1\nNew: Blender 5.3.1"))
}

func entry(_ versions: String, unclear: Bool = false, exploited: String = "") throws -> KnownHoles.Entry {
    try JSONDecoder().decode(KnownHoles.Entry.self, from: Data(#"{"versions":[\#(versions)],"unclear":\#(unclear),"exploited":{\#(exploited)}}"#.utf8))
}

@Test(arguments: [
    // installed, build, expected; fixed in 1.5, 2.3.4 and 16.118.26120614
    ("1.4.9", nil, .hole), ("1.5", nil, .unknown), ("1.6", nil, .unknown),
    ("2.0", nil, .hole), ("2.3.3", "7", .hole), ("2.3.4", nil, .unknown),
    ("16.118.1", "16.118.26110100", .hole), ("16.118.1", "16.118.26121929", .noKnownHole), ("16.119", nil, .noKnownHole), ("17.0", nil, .noKnownHole),
    ("16", nil, .unknown), ("", nil, .unknown), ("latest", nil, .unknown),
] as [(String, String?, Safety)])
func knowsVersionsWithAHole(version: String, build: String?, expected: Safety) throws {
    let ranges = #"["0","1.5"],["2","2.3.4"],["16","16.118.26120614"]"#
    #expect(try entry(ranges).safety(of: version, build: build) == expected)
    // Doubt takes away the green shield, never the red one.
    #expect(try entry(ranges, unclear: true).safety(of: version, build: build) == (expected == .hole ? .hole : .unknown))
}

@Test func knowsWhichHolesAreAttacked() throws {
    let entry = try entry(#"["0","1.5"],["2"]"#, exploited: #""CVE-1":[["0","1.2"]]"#)
    #expect(entry.attacks(on: "1.1", build: nil) == ["CVE-1"] && entry.attacks(on: "1.2", build: nil).isEmpty)
    #expect(entry.safety(of: "3.0", build: nil) != .hole)
}

@Test func onlyBelievesHolesCountedLikeTheApp() throws {
    let entry = try entry(#"["0","27.3.1"]"#)
    #expect(entry.countsLike("26.0", latest: "28.1") && entry.countsLike("27.0.1", latest: "27.0.1"))
    #expect(!entry.countsLike("3.1", latest: "3.2"))
    #expect(entry.countsLike("18.5", latest: nil) && !entry.countsLike("3.1", latest: nil))
}

@Test func namesAppsLikeTheJob() {  // the same examples as in test_known_holes.py
    #expect(KnownHoles.key(bundleID: "com.apple.Safari", name: "Safari") == "apple/safari")
    #expect(KnownHoles.key(bundleID: "com.fortinet.FortiClient", name: "FortiClient") == "fortinet/forticlient")
    #expect(KnownHoles.key(bundleID: "com.microsoft.rdc.macos", name: "Microsoft Remote Desktop") == "microsoft/remotedesktop")
    #expect(KnownHoles.key(bundleID: "com.nextcloud.desktopclient", name: "Nextcloud") == "nextcloud/nextcloud")
    #expect(KnownHoles.key(bundleID: "", name: "") == "/")
}

@Test func judgesAppsWithTheList() throws {
    let chess = try #require(InstalledApp(url: URL(filePath: "/System/Applications/Chess.app")))
    let list = try JSONDecoder().decode(KnownHoles.self, from: Data(#"""
    {"until":"2026-12-30","casks":{"chess":{"versions":[["0","999"]],"unclear":false,"exploited":{}}},"apps":{"apple/chess":{"versions":[["0","0.1"]],"unclear":false,"exploited":{}}}}
    """#.utf8))
    func row(cask: String?, latest: String? = nil, on day: String) throws -> AppRow {
        var row = AppRow(app: chess, release: nil, selfUpdating: false)
        row.holes = list.entry(for: chess, cask: cask, latest: latest, now: try Date("\(day)T12:00:00Z", strategy: .iso8601))
        return row
    }
    let open = try row(cask: "chess", latest: "999", on: "2026-12-31"), safe = try row(cask: nil, on: "2026-12-31")
    #expect(open.safety == .hole && safe.safety == .noKnownHole && open.rank < safe.rank)
    // A list of last month can still warn, but not reassure.
    #expect(try row(cask: "chess", latest: "999", on: "2027-01-30").safety == .hole)
    #expect(try row(cask: nil, on: "2027-01-30").safety == .unknown)
    #expect(try row(cask: nil, latest: "1.0", on: "2026-12-31").safety == .unknown)  // Chess is at 3.x
    #expect(AppRow(app: chess, release: nil, selfUpdating: false).safety == .unknown)
}

/// One after the other, because these change the same settings.
@MainActor @Suite(.serialized) struct ReportsUpdates {
    private actor Source {
        var releases: [(InstalledApp, String, Route)] = []
        var isComplete = true
        func offer(_ releases: [(InstalledApp, String, Route)], isComplete: Bool = true) { (self.releases, self.isComplete) = (releases, isComplete) }
        func check() -> CheckResult {
            CheckResult(rows: releases.map { AppRow(app: $0.0, release: Release(version: $0.1, route: $0.2, source: ""), selfUpdating: false) }, isComplete: isComplete)
        }
    }

    private let page = Route.website(URL(string: "https://localhost:1")!)
    private let unreachable = Route.download(URL(string: "https://localhost:1/x.zip")!, sha256: nil, needsPassword: false)

    private func makeApp(bundleID: String = "com.example.patchino-test") throws -> InstalledApp {
        let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoTest-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "1.0"]
        try info.write(to: app.appending(path: "Contents/Info.plist"))
        return try #require(InstalledApp(url: app))
    }

    /// Refreshing always checks here, because these apps are not in the Applications folder.
    private func messages(_ model: UpdateModel) async -> [Message] {
        var messages: [Message] = []
        model.notify = { messages.append($0) }
        await model.refresh()
        return messages
    }

    private func settle(_ version: String, _ apps: [InstalledApp], in model: UpdateModel) {
        for app in apps { model.firstSeen[app.url.path] = [version: .distantPast] }
    }

    @Test func installsOnlyVersionsThatHaveSettled() async throws {
        let app = try makeApp(), source = Source(), log = Log()
        let model = UpdateModel { await source.check() } install: { try await log.install($0) }
        let before = (model.automatic, model.firstSeen)
        defer { (model.automatic, model.firstSeen) = before; try? FileManager.default.removeItem(at: app.url) }
        model.automatic = [app.url.path]
        await source.offer([(app, "1.1", unreachable)])
        await model.refresh()
        #expect(log.events.isEmpty)
        // The date survives a restart and a source that is down for a while, but not an app that is up to date.
        let seen = try #require(model.firstSeen[app.url.path])
        #expect(seen.keys.sorted() == ["1.1"] && UpdateModel().firstSeen[app.url.path] == seen)
        await source.offer([(app, "", unreachable)])
        await model.refresh()
        #expect(model.firstSeen[app.url.path] == seen)
        await source.offer([(app, "1.0", unreachable)])
        await model.refresh()
        #expect(model.firstSeen[app.url.path] == nil)

        // Anything the user starts goes ahead.
        await source.offer([(app, "1.1", unreachable)])
        await model.refresh()
        #expect(model.bulkUpdates.count == 1 && log.events.isEmpty)
        await model.update(model.bulkUpdates)
        #expect(log.events == ["install \(app.name)"])
    }

    @Test func doesNotWaitWithAKnownHole() async throws {
        let app = try makeApp(), log = Log()
        var row = AppRow(app: app, release: Release(version: "1.1", route: unreachable, source: ""), selfUpdating: false)
        row.holes = try entry(#"["0","1.1"]"#)
        let found = CheckResult(rows: [row], isComplete: true)
        let model = UpdateModel { found } install: { try await log.install($0) }
        let before = (model.automatic, model.firstSeen)
        defer { (model.automatic, model.firstSeen) = before; try? FileManager.default.removeItem(at: app.url) }
        model.automatic = [app.url.path]
        await model.refresh()
        #expect(log.events == ["install \(app.name)"])
    }

    @Test func updatesEverythingWhileIdle() async throws {
        let apps = try (1...3).map { _ in try makeApp() }, open = try makeApp(bundleID: "com.apple.dock"), major = try makeApp(), source = Source(), log = Log()
        let model = UpdateModel { await source.check() } install: { try await log.install($0) }
        let before = (model.automatic, model.firstSeen, model.waiting)
        defer {
            (model.automatic, model.firstSeen, model.waiting) = before
            for key in ["updatesWhenIdle", "manual"] { UserDefaults.standard.removeObject(forKey: key) }
            for app in apps + [open, major] { try? FileManager.default.removeItem(at: app.url) }
        }
        var isIdle = true
        model.isIdle = { isIdle }
        await source.offer((apps + [open]).map { ($0, "1.1", unreachable) } + [(major, "2.0", unreachable)])
        settle("1.1", apps + [open], in: model)
        settle("2.0", [major], in: model)
        await model.refresh()
        #expect(!model.updatesWhenIdle && log.events.isEmpty && model.badgeCount == 5)  // off by default

        model.updatesWhenIdle = true
        model.setAutomatic(false, for: try #require(model.rows.first { $0.id == apps[2].url.path }))
        #expect(model.updateCount == 5 && model.badgeCount == 2)  // the one left out and the major version
        #expect(!model.isAutomatic(AppRow(app: apps[0], release: Release(version: "1.1", route: page, source: ""), selfUpdating: false)))
        #expect(UpdateModel().updatesWhenIdle && UpdateModel().manual == [apps[2].url.path])  // survives a restart
        isIdle = false
        await model.refresh()
        #expect(log.events.isEmpty)
        // Back during the first update.
        isIdle = true
        model.isIdle = { isIdle && log.events.isEmpty }
        await model.refresh()
        #expect(log.events == ["install \(apps[0].name)"] && model.installing.isEmpty && model.errors.isEmpty)
        model.isIdle = { true }
        await source.offer((apps[1...] + [open]).map { ($0, "1.1", unreachable) } + [(major, "2.0", unreachable)])
        await model.refresh()
        #expect(log.events == apps[..<2].map { "install \($0.name)" })
    }

    @Test(arguments: ["switch off", "leave out", "skip", "updates itself", "removed", "another app"]) func looksAgainBeforeTheNextUpdate(change: String) async throws {
        let first = try makeApp(), second = try makeApp(), source = Source(), log = Log()
        let model = UpdateModel { await source.check() } install: { try await log.install($0) }
        let before = (model.automatic, model.firstSeen)
        defer {
            (model.automatic, model.firstSeen) = before
            for key in ["updatesWhenIdle", "manual", "skipped"] { UserDefaults.standard.removeObject(forKey: key) }
            for app in [first, second] { try? FileManager.default.removeItem(at: app.url) }
        }
        await source.offer([(first, "1.1", unreachable), (second, "1.1", unreachable)])
        settle("1.1", [first, second], in: model)
        model.isIdle = { true }
        model.updatesWhenIdle = true
        log.meanwhile = {
            let row = try #require(model.rows.first { $0.id == second.url.path })
            switch change {
            case "switch off": model.updatesWhenIdle = false
            case "leave out": model.setAutomatic(false, for: row)
            case "skip": model.setSkipped(true, for: row)
            case "removed": try FileManager.default.removeItem(at: second.url)
            default:
                let info: NSDictionary = change == "another app" ? ["CFBundleIdentifier": "com.example.another", "CFBundleShortVersionString": "1.0"]
                    : ["CFBundleIdentifier": second.bundleID, "CFBundleShortVersionString": "1.2"]
                try info.write(to: second.url.appending(path: "Contents/Info.plist"))
            }
        }
        await model.refresh()
        #expect(log.events == ["install \(first.name)"] && model.errors.isEmpty)
    }

    @Test func oneRoundAtATime() async throws {
        let first = try makeApp(), second = try makeApp(), source = Source(), log = Log()
        let model = UpdateModel { await source.check() } install: { await log.pause(); try await log.install($0) }
        let before = (model.automatic, model.firstSeen)
        defer { (model.automatic, model.firstSeen) = before; for app in [first, second] { try? FileManager.default.removeItem(at: app.url) } }
        await source.offer([(first, "1.1", unreachable), (second, "1.1", unreachable)])
        settle("1.1", [first, second], in: model)
        model.automatic = [first.url.path, second.url.path]
        model.notify = { log.events.append($0.title) }
        log.pause = {
            log.pause = {}
            await model.refresh()  // such as from opening the panel
            #expect(log.events.isEmpty)
        }
        await model.refresh()
        #expect(log.events == ["install \(first.name)", "install \(second.name)", "\(first.name) and \(second.name) were updated"])
    }

    @Test func installsNothingDuringACheck() async throws {
        let app = try makeApp(), log = Log()
        let found = CheckResult(rows: [AppRow(app: app, release: Release(version: "1.1", route: unreachable, source: ""), selfUpdating: false)], isComplete: true)
        let model = UpdateModel { await log.pause(); return found } install: { try await log.install($0) }
        let before = model.firstSeen
        defer { model.firstSeen = before; UserDefaults.standard.removeObject(forKey: "updatesWhenIdle"); try? FileManager.default.removeItem(at: app.url) }
        settle("1.1", [app], in: model)
        model.isIdle = { true }
        model.updatesWhenIdle = true
        await model.check()
        #expect(model.badgeCount == 0)
        log.pause = {
            log.pause = {}
            await model.refresh()  // another round
            #expect(log.events.isEmpty)
        }
        log.failure = InstallError("No permission")
        await model.refresh()
        #expect(log.events.count == 1 && model.badgeCount == 1)  // failed, so it needs the user
    }

    @Test func failedAutomaticUpdateOnce() async throws {
        let app = try makeApp(), source = Source(), model = UpdateModel { await source.check() }
        let before = model.automatic
        defer { model.automatic = before; try? FileManager.default.removeItem(at: app.url) }
        await source.offer([(app, "1.1", unreachable)])
        #expect(await messages(model).isEmpty)  // not automatic
        model.automatic = [app.url.path]
        #expect(await messages(model).isEmpty)  // too new
        settle("1.1", [app], in: model)
        #expect(await messages(model).map(\.title) == ["\(app.name) could not be updated"])
        #expect(await messages(model).isEmpty)
    }

    @Test func appsThatStayOpenOnce() async throws {
        // The Dock is always open.
        let open = try makeApp(bundleID: "com.apple.dock"), closed = try makeApp(), source = Source(), log = Log()
        let model = UpdateModel { await source.check() } install: { try await log.install($0) }
        let before = (model.automatic, model.waiting), id = open.url.path
        defer { (model.automatic, model.waiting) = before; for app in [open, closed] { try? FileManager.default.removeItem(at: app.url) } }
        await source.offer([(open, "1.1", unreachable)])
        #expect(await messages(model).isEmpty && model.waiting.isEmpty)  // not automatic
        model.automatic = [id, closed.url.path]
        #expect(await messages(model).isEmpty && model.waiting.isEmpty)  // too new
        for app in [open, closed] { model.firstSeen[app.url.path] = ["1.0.1": .distantPast] }
        #expect(await messages(model).isEmpty)
        let since = try #require(model.waiting[id])
        #expect(UpdateModel().waiting[id] == since)  // survives a restart
        await source.offer([(open, "1.2", unreachable)])
        #expect(await messages(model).isEmpty && model.waiting[id] == since)

        model.waiting[id] = Date() - 3 * 24 * 3600
        await source.offer([(open, "1.2", unreachable)], isComplete: false)
        #expect(await messages(UpdateModel { await source.check() }).isEmpty)  // offline
        await source.offer([(open, "1.2", unreachable), (closed, "1.1", unreachable)])
        model.firstSeen[closed.url.path] = ["1.0.1": .distantPast]
        let told = await messages(model)
        #expect(told.last == Message(title: "\(open.name) can't be updated while it is open", body: "\(open.name) 1.2", app: id, updates: [id]))
        #expect(told.count == 2 && log.events == ["install \(closed.name)"])
        #expect(await messages(model).isEmpty)

        // The button tells how it went.
        log.failure = InstallError("Quit it first")
        model.notify = { log.events.append($0.title) }
        await model.updateWaiting([id])
        log.failure = nil
        await model.updateWaiting([id])
        #expect(log.events.dropFirst() == ["install \(open.name)", "\(open.name) could not be updated", "install \(open.name)", "\(open.name) was updated"])
        await source.offer([(try #require(InstalledApp(url: open.url)), "1.1", unreachable)])
        #expect(await messages(model).isEmpty && model.waiting.isEmpty)
    }

    @Test func newVersionsOnce() async throws {
        let a = try makeApp(), b = try makeApp(), source = Source(), model = UpdateModel { await source.check() }
        let before = model.automatic
        defer {
            model.automatic = before
            model.announcesNewVersions = false
            for app in [a, b] { try? FileManager.default.removeItem(at: app.url) }
        }
        await source.offer([(a, "1.1", page), (b, "1.1", page)])
        #expect(await messages(model).isEmpty)  // switched off
        model.announcesNewVersions = true
        #expect(await messages(model).isEmpty)  // was already waiting
        await source.offer([(a, "1.2", page), (b, "1.1", page)])
        #expect(await messages(model) == [Message(title: "New version of \(a.name)", body: "\(a.name) 1.2", app: a.url.path)])
        #expect(await messages(model).isEmpty)

        let restarted = UpdateModel { await source.check() }
        #expect(await messages(restarted).isEmpty)
        // A source that is down for a while.
        await source.offer([(a, "1.1", page)])
        #expect(await messages(restarted).isEmpty)
        await source.offer([(a, "1.2", page), (b, "1.1", page)])
        #expect(await messages(restarted).isEmpty)
        // A check by hand shows the list itself.
        await source.offer([(a, "1.3", page), (b, "1.1", page)])
        await restarted.check()
        #expect(await messages(restarted).isEmpty)

        // Automatic: Patchino reports the result, in the same message. What it can't install is announced.
        restarted.automatic = [a.url.path, b.url.path]
        settle("1.2", [b], in: restarted)
        await source.offer([(a, "1.4", page), (b, "1.2", unreachable)])
        let combined = await messages(restarted)
        #expect(combined.map(\.title) == ["\(b.name) could not be updated"])
        #expect(combined.first?.app == b.url.path)
        #expect(combined.first?.body.hasSuffix("\nNew: \(a.name) 1.4") == true)
    }

    @Test func skippedVersions() async throws {
        let app = try makeApp(), id = app.url.path, source = Source(), model = UpdateModel { await source.check() }
        let before = model.automatic
        defer { model.automatic = before; model.announcesNewVersions = false; try? FileManager.default.removeItem(at: app.url) }
        func latest(_ version: String, in model: UpdateModel) async throws -> String {
            await source.offer([(app, version, unreachable)])
            #expect(await messages(model).isEmpty)
            return try #require(model.rows.first).latest
        }
        #expect(try await latest("1.1", in: model) == "1.1")
        model.setSkipped(true, for: model.rows[0])
        model.automatic = [id]
        #expect(model.updateCount == 0 && model.bulkUpdates.isEmpty && model.rows[0].latest == "Skipped 1.1")
        let restarted = UpdateModel { await source.check() }
        #expect(try await latest("1.1", in: restarted) == "Skipped 1.1")
        restarted.automatic = []
        #expect(try await latest("1.2", in: restarted) == "1.2")
        // All of a new major version, but not the next one.
        #expect(try await latest("2.0", in: restarted) == "2.0")
        restarted.setSkipped(true, for: restarted.rows[0])
        #expect(try await latest("2.0.1", in: restarted) == "Skipped 2.0.1")
        #expect(try await latest("1.3", in: restarted) == "1.3")
        #expect(try await latest("3.0", in: restarted) == "3.0")
        #expect(try await latest("2.1", in: restarted) == "Skipped 2.1")
        restarted.setSkipped(false, for: restarted.rows[0])
        #expect(restarted.updateCount == 1 && restarted.skipped[id] == nil)
    }

    @Test func attacksOnce() async throws {
        actor Source {
            var row: AppRow
            init(_ row: AppRow) { self.row = row }
            func add(_ entry: KnownHoles.Entry) { row.holes = entry }
            func check() -> CheckResult { CheckResult(rows: [row], isComplete: true) }
        }
        func entry(_ exploited: String) throws -> KnownHoles.Entry { try PatchinoTests.entry(#"["0","1.1"]"#, exploited: exploited) }
        let app = try makeApp(), source = Source(AppRow(app: app, release: Release(version: "1.1", route: page, source: ""), selfUpdating: false))
        defer {
            UserDefaults.standard.removeObject(forKey: "reportedAttacks")
            try? FileManager.default.removeItem(at: app.url)
        }
        let model = UpdateModel { await source.check() }
        try await source.add(entry(""))
        #expect(await messages(model).isEmpty)  // a hole, but no attacks
        try await source.add(entry(#""CVE-1":[["0","1.1"]]"#))
        #expect(await messages(model) == [Message(title: "A security hole in \(app.name) is used in attacks", body: "\(app.name): update to 1.1", app: app.url.path)])
        #expect(await messages(model).isEmpty)
        #expect(await messages(UpdateModel { await source.check() }).isEmpty)
        // A skipped version can be the one that helps.
        model.setSkipped(true, for: model.rows[0])
        try await source.add(entry(#""CVE-1":[["0","1.1"]],"CVE-3":[["0","1.1"]]"#))
        #expect(await messages(model).map(\.body) == ["\(app.name): update to 1.1"])
        model.setSkipped(false, for: model.rows[0])
        try await source.add(entry(#""CVE-1":[["0","1.1"]],"CVE-2":[["0","1.2"]]"#))
        #expect(await messages(model).map(\.body) == ["\(app.name): no update yet"])
    }

    @Test func takesOverUpdatesFromOutside() async throws {
        let a = try makeApp(), b = try makeApp(), source = Source(), log = Log(), model = UpdateModel { await source.check() }
        defer { for app in [a, b] { try? FileManager.default.removeItem(at: app.url) } }
        await source.offer([(a, "1.1", page), (b, "1.2", page)])
        await model.check()
        // Nothing of this may come from a new check.
        await source.offer([])
        for row in model.rows { try log.install(row) }  // both are 1.1 now
        model.takeOver(try [a, b].map { try #require(InstalledApp(url: $0.url)) })
        #expect(model.rows.map(\.installed) == ["1.1", "1.1"] && model.rows.map(\.status) == [.current, .update])
        #expect(model.rows.map(\.wasJustUpdated) == [true, false] && model.updateCount == 1)
    }

    @Test func nothingAtTheFirstCompleteCheck() async throws {
        let a = try makeApp(), b = try makeApp(), source = Source(), model = UpdateModel { await source.check() }
        defer {
            model.announcesNewVersions = false
            for app in [a, b] { try? FileManager.default.removeItem(at: app.url) }
        }
        model.announcesNewVersions = true
        await source.offer([(a, "1.1", page)], isComplete: false)
        #expect(await messages(model).isEmpty)
        await source.offer([(a, "1.1", page), (b, "1.1", page)])
        #expect(await messages(model).isEmpty)
        await source.offer([(a, "1.1", page), (b, "1.2", page)])
        #expect(await messages(model).map(\.title) == ["New version of \(b.name)"])
    }

    /// Writes down what happens in which order. Installing makes the app version 1.1.
    @MainActor private final class Log {
        var events: [String] = []
        var failure: InstallError?
        /// What happens while an app is being installed.
        var meanwhile: () throws -> Void = {}
        var pause: @MainActor () async -> Void = {}
        func install(_ row: AppRow) throws {
            events.append("install \(row.name)")
            try meanwhile()
            if let failure { throw failure }
            let info: NSDictionary = ["CFBundleIdentifier": row.app.bundleID, "CFBundleShortVersionString": "1.1"]
            try info.write(to: row.app.url.appending(path: "Contents/Info.plist"))
        }
    }

    private func updatePatchino(_ work: (_ model: UpdateModel, _ log: Log, _ patchino: InstalledApp, _ other: InstalledApp) async throws -> Void) async throws {
        let patchino = try makeApp(), other = try makeApp(), source = Source(), log = Log()
        await source.offer([(patchino, "1.1", unreachable), (other, "1.1", unreachable)])
        let model = UpdateModel { await source.check() } install: { try await log.install($0) }
        model.notify = { log.events.append($0.title) }
        model.restart = { log.events.append("restart") }
        let before = model.automatic
        defer { model.automatic = before; for app in [patchino, other] { try? FileManager.default.removeItem(at: app.url) } }
        settle("1.1", [patchino, other], in: model)
        try await InstalledApp.$ownPath.withValue(patchino.url.path) { try await work(model, log, patchino, other) }
    }

    @Test func onlyQuitsTheAppTheUserUpdates() async throws {
        let app = try makeApp(), row = AppRow(app: app, release: Release(version: "1.1", route: unreachable, source: ""), selfUpdating: false), log = Log()
        let found = CheckResult(rows: [row], isComplete: true)
        let model = UpdateModel { found } install: { _ in
            await MainActor.run { log.events.append(mayQuitApps ? "may quit" : "may not quit") }
            throw InstallError("Not now")
        }
        let before = model.automatic
        defer { model.automatic = before; try? FileManager.default.removeItem(at: app.url) }
        model.automatic = [row.id]
        settle("1.1", [app], in: model)
        await model.refresh()
        await model.update(model.bulkUpdates)
        await model.update([row], mayQuit: true)
        #expect(log.events == ["may not quit", "may not quit", "may quit"])
    }

    @Test func updatesItselfLastAndRestarts() async throws {
        try await updatePatchino { model, log, patchino, other in
            model.automatic = [other.url.path]
            await model.refresh()
            #expect(log.events.prefix(2) == ["install \(other.name)", "install \(patchino.name)"])
            #expect(log.events.count == 4 && log.events[2].hasSuffix("were updated") && log.events.last == "restart")
        }
    }

    @Test func installsNothingBetweenItsUpdateAndTheRestart() async throws {
        try await updatePatchino { model, log, patchino, other in
            model.automatic = [other.url.path]
            model.firstSeen[other.url.path] = nil
            log.meanwhile = { model.firstSeen[other.url.path] = ["1.1": .distantPast] }
            await model.refresh()
            #expect(log.events == ["install \(patchino.name)", "\(patchino.name) was updated", "restart"])
        }
    }

    @Test func doesNotRestartWhileItsWindowIsOpen() async throws {
        try await updatePatchino { model, log, patchino, _ in
            model.hasOpenWindow = { true }
            await model.refresh()
            #expect(log.events.isEmpty)
            #expect(!model.bulkUpdates.contains { $0.id == patchino.url.path })
            await model.update(model.rows.filter { $0.id == patchino.url.path })
            #expect(log.events == ["install \(patchino.name)", "restart"])
        }
    }

    @Test func keepsRunningWhenItsUpdateFails() async throws {
        try await updatePatchino { model, log, patchino, _ in
            log.failure = InstallError("The download does not match its checksum")
            await model.refresh()
            #expect(log.events == ["install \(patchino.name)", "\(patchino.name) could not be updated"])
            #expect(model.errors[patchino.url.path] != nil)

            log.failure = nil
            log.events = []
            model.restart = { throw InstallError("Could not start") }
            await model.update(model.rows.filter { $0.id == patchino.url.path })
            #expect(model.errors[patchino.url.path] == "Could not start" && !model.isQuitting)

            // Tries again later, also when the list was checked in the meantime.
            model.restart = { log.events.append("restart") }
            await model.check()
            await model.refresh()
            #expect(log.events.last == "restart")
        }
    }

    @Test func leavesItselfAloneWhenSwitchedOff() async throws {
        try await updatePatchino { model, log, patchino, _ in
            await model.check()
            let row = try #require(model.rows.first { $0.id == patchino.url.path })
            #expect(model.isAutomatic(row))
            model.setAutomatic(false, for: row)
            defer { UserDefaults.standard.removeObject(forKey: "updatesPatchino") }
            await model.refresh()
            #expect(log.events.isEmpty && !model.isAutomatic(row))
        }
    }
}
