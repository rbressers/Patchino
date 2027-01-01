import Foundation
import Testing
@testable import Patchino

private let download = Route.download(URL(string: "https://localhost:1/x.zip")!, sha256: nil, needsPassword: false)

@MainActor @Suite struct Agents {
    private func makeRow(_ latest: String = "1.1", _ route: Route? = download, notes: String? = nil) throws -> AppRow {
        let app = FileManager.default.temporaryDirectory.appending(path: "PatchinoAgent-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": "com.example.patchino-agent", "CFBundleShortVersionString": "1.0"]
        try info.write(to: app.appending(path: "Contents/Info.plist"))
        return AppRow(app: try #require(InstalledApp(url: app)), release: Release(version: latest, route: route, source: "Test", notes: notes), selfUpdating: false)
    }

    private actor Installs {
        var started: [(String, mayQuit: Bool)] = []
        func add(_ row: AppRow) { started.append((row.id, mayQuitApps)) }
    }

    /// A server that has checked the apps already.
    private func server(_ rows: [AppRow], _ installs: Installs = Installs()) async -> AgentServer {
        let model = UpdateModel { CheckResult(rows: rows, isComplete: true) } install: { await installs.add($0) }
        await model.check()
        return AgentServer(model: model)
    }

    private func send(_ method: String, _ params: [String: Any] = [:], version: String = "2026-07-28", to server: AgentServer) async throws -> [String: Any] {
        let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": version, "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": method, "params": params.merging(["_meta": meta]) { $1 }]
        let answer = try #require(await server.reply(to: JSONSerialization.data(withJSONObject: request)))
        #expect(!answer.contains(UInt8(ascii: "\n")))
        let response = try #require(JSONSerialization.jsonObject(with: answer) as? [String: Any])
        #expect(response["id"] as? Int == 7)
        return response
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:], on server: AgentServer) async throws -> (text: String, json: [String: Any], isError: Bool) {
        let result = try #require(try await send("tools/call", ["name": tool, "arguments": arguments], to: server)["result"] as? [String: Any])
        #expect(result["resultType"] as? String == "complete")
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        return (text, (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:], result["isError"] as? Bool == true)
    }

    private func code(_ response: [String: Any]) -> Int? { (response["error"] as? [String: Any])?["code"] as? Int }

    @Test func speaksOneVersionOfTheProtocol() async throws {
        let server = await server([])
        let found = try #require(try await send("server/discover", to: server)["result"] as? [String: Any])
        #expect(found["supportedVersions"] as? [String] == ["2026-07-28"] && found["resultType"] as? String == "complete" && found["ttlMs"] is Int)
        #expect((found["capabilities"] as? [String: Any])?["tools"] != nil)

        let old = try await send("tools/list", version: "2025-11-25", to: server)
        #expect(code(old) == -32022 && ((old["error"] as? [String: Any])?["data"] as? [String: Any])?["supported"] as? [String] == ["2026-07-28"])
        #expect(code(try await send("initialize", ["protocolVersion": "2025-11-25"], to: server)) == -32022)
        #expect(code(try await send("resources/list", to: server)) == -32601)
        #expect(code(try await send("tools/call", ["name": "remove_app"], to: server)) == -32602)

        func raw(_ text: String) async throws -> [String: Any]? {
            try await server.reply(to: Data(text.utf8)).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        #expect(code(try #require(try await raw("{"))) == -32700)
        #expect(code(try #require(try await raw("[]"))) == -32600)
        #expect(code(try #require(try await raw(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))) == -32602)  // without _meta
        #expect(try await raw(#"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#) == nil)
    }

    @Test func listsWhatNeedsAttention() async throws {
        var hole = try makeRow("1.2")
        hole.holes = try PatchinoTests.entry(#"["0","1.1"]"#, exploited: #""CVE-1":[["0","1.1"]]"#)
        let current = try makeRow("1.0"), server = await server([current, hole])
        let list = try await call("list_apps", on: server).json, apps = try #require(list["apps"] as? [[String: Any]])
        #expect(apps.map { $0["name"] as? String } == [hole.name] && list["apps_not_shown"] as? Int == 1 && list["last_check"] != nil)
        let app = try #require(apps.first)
        #expect(app["installed"] as? String == "1.0" && app["latest"] as? String == "1.2" && app["state"] as? String == "update_available")
        #expect(app["known_security_hole"] as? String == "yes" && app["used_in_attacks"] as? [String] == ["CVE-1"] && app["update_fixes_known_holes"] as? Bool == true)
        #expect(app["you_can_update"] as? Bool == true && app["user_must"] == nil && app["major_update"] == nil)
        hole.holes = try PatchinoTests.entry(#"["0","1.2.26120614"]"#)  // the build number, while the source has the version
        let unsure = try #require(try await call("list_apps", on: self.server([hole])).json["apps"] as? [[String: Any]]).first
        #expect(unsure?["known_security_hole"] as? String == "yes" && unsure?["update_fixes_known_holes"] == nil)
        #expect((try await call("list_apps", ["show": "all"], on: server).json["apps"] as? [Any])?.count == 2)
        #expect(try await call("list_apps", ["show": "some"], on: server).isError)
    }

    @Test func updatesOnlyWhatUpdateAllWould() async throws {
        let page = URL(string: "https://localhost:1")!
        let fine = try makeRow()
        let refused = [
            try makeRow("2.0"), try makeRow("1.0"), try makeRow("1.1", nil), try makeRow("1.1", .appStore(page)), try makeRow("1.1", .website(page)), try makeRow("1.1", .openApp),
            try makeRow("1.1", .download(page, sha256: nil, needsPassword: true)), try makeRow("1.1", .homebrew(token: "x", needsPassword: true)),
        ]
        let patchino = try makeRow(), installs = Installs(), rows = [fine, patchino] + refused
        defer { for row in rows { try? FileManager.default.removeItem(at: row.app.url) } }
        try await InstalledApp.$ownPath.withValue(patchino.id) {
            let server = await server(rows, installs)
            // The same rule in both places, so the list never promises what the update refuses.
            let list = try #require(try await call("list_apps", ["show": "all"], on: server).json["apps"] as? [[String: Any]])
            #expect(list.filter { $0["you_can_update"] as? Bool == true }.map { $0["name"] as? String } == [fine.name])

            let result = try await call("update_apps", ["ids": rows.map(\.id) + ["/Applications/Nothing.app"]], on: server).json
            #expect(result["started"] as? [String] == [fine.id])
            #expect((result["not_started"] as? [[String: Any]])?.count == refused.count + 2)
            #expect(try await call("update_apps", ["ids": [String]()], on: server).isError)
            #expect(try await call("update_apps", ["ids": "all"], on: server).isError)
            while await installs.started.isEmpty || !server.model.installing.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            let started = await installs.started
            #expect(started.map(\.0) == [fine.id] && started.allSatisfy { !$0.mayQuit })
            // This test installs nothing, so the list has to tell that it failed.
            let after = try #require(try await call("list_apps", on: server).json["apps"] as? [[String: Any]]).first { $0["name"] as? String == fine.name }
            #expect(after?["error"] as? String == "The version did not change after updating")
        }
    }

    @Test func leavesASkippedVersionAlone() async throws {
        let row = try makeRow(), installs = Installs()
        let model = UpdateModel { CheckResult(rows: [row], isComplete: true) } install: { await installs.add($0) }
        defer { model.setSkipped(false, for: row) }
        await model.check()
        model.setSkipped(true, for: row)
        let server = AgentServer(model: model)
        let app = try #require((try await call("list_apps", ["show": "all"], on: server).json["apps"] as? [[String: Any]])?.first)
        #expect(app["state"] as? String == "update_skipped_by_user" && app["latest"] == nil)
        let refused = try #require((try await call("update_apps", ["ids": [row.id]], on: server).json["not_started"] as? [[String: Any]])?.first)
        #expect(refused["reason"] as? String == "do nothing, the user skipped this version")
        #expect(await installs.started.isEmpty)
    }

    @Test func givesReleaseNotes() async throws {
        let short = try makeRow(notes: "Fixes a crash"), long = try makeRow(notes: String(repeating: "x", count: 20_000)), none = try makeRow()
        let server = await server([short, long, none])
        #expect(try await call("release_notes", ["id": short.id], on: server).json["notes"] as? String == "Fixes a crash")
        let cut = try await call("release_notes", ["id": long.id], on: server).json
        #expect((cut["notes"] as? String)?.count == 10_000 && cut["notes_are_cut_off"] as? Bool == true)
        #expect(try await call("release_notes", ["id": none.id], on: server).json["notes"] == nil)
        #expect(try await call("release_notes", on: server).isError)
    }

    @Test func talksOverTheSocket() async throws {
        let socket = URL(filePath: "/tmp/patchino-\(UUID().uuidString.prefix(8))/agents.socket")
        defer { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        let listener = try #require(listen(at: socket) { message in
            if message == Data("off".utf8) { throw CancellationError() }
            return message == Data("quiet".utf8) ? nil : Data("got ".utf8) + message
        })
        defer { listener.cancel() }
        #expect(try FileManager.default.attributesOfItem(atPath: socket.path)[.posixPermissions] as? Int == 0o600)

        /// Sends the parts and reads until the server hangs up.
        func talk(_ parts: [String], thenClose: Bool) async throws -> String {
            let file = FileHandle(fileDescriptor: try #require(connect(to: socket)), closeOnDealloc: true)
            for part in parts {
                try file.write(contentsOf: Data(part.utf8))
                try await Task.sleep(for: .milliseconds(20))
            }
            if thenClose { shutdown(file.fileDescriptor, SHUT_WR) }
            return String(decoding: try await Task.detached { try file.readToEnd() ?? Data() }.value, as: UTF8.self)
        }
        // One agent that waits doesn't hold up another one.
        let waiting = try #require(connect(to: socket))
        defer { close(waiting) }
        // Several messages at once, one in two parts, and a character that some readers take for the end of a line.
        #expect(try await talk(["one\nquiet\ntw", "o\u{2028}\n"], thenClose: true) == "got one\ngot two\u{2028}\n")
        #expect(try await talk(["off\nmore\n"], thenClose: false) == "")
    }
}

@Test func findsReleaseNotes() throws {
    let feed = Data(#"""
    <rss xmlns:sparkle="x"><channel><item><sparkle:shortVersionString>2.0</sparkle:shortVersionString><sparkle:releaseNotesLink>https://example.com/notes</sparkle:releaseNotesLink>
    <description><![CDATA[<style>b { color: red }</style><b>Fixes</b> a crash]]></description><enclosure url="https://example.com/a.zip"/></item></channel></rss>
    """#.utf8)
    let release = try #require(try sparkleRelease(appcast: feed))
    #expect(release.notes == "Fixes a crash" && release.page?.absoluteString == "https://example.com/notes")

    let json = Data(#"[{"tag_name":"v2.0","html_url":"https://github.com/a/b/releases/tag/v2.0","prerelease":false,"assets":[],"body":"Faster"}]"#.utf8)
    #expect(try gitHubRelease(json: json, installed: nil)?.notes == "Faster")
    #expect(gitHubReleasePage(download: URL(string: "https://github.com/a/b/releases/download/v2.0/b.dmg")!)?.absoluteString == "https://github.com/a/b/releases/tag/v2.0")
    #expect(gitHubReleasePage(download: URL(string: "https://example.com/b.dmg")!) == nil)
}

@Test func makesReleaseNotesReadable() {
    func text(_ notes: String) -> String { String(readableNotes(notes).characters) }
    #expect(text("## What's Changed ##\r\n\r\n\r\n\r\n* Fix **one** by @me\r\n  - `List<String>` & more\r\n") == "What's Changed\n\n• Fix one by @me\n  • List<String> & more")
    #expect(text("<!-- made by\na tool -->\n<details><summary>More</summary>\n![screen](https://x/a.png)Faster</details>") == "More\nFaster")
    #expect(text("```\n# not a heading\n* x\n```") == "# not a heading\n* x")
    #expect(text("New\n\n---\n\nOld") == "New\n\nOld")
    #expect(text("") == "" && text("<img src='https://x/a.png'>") == "")
    #expect(readableNotes("# Big").runs.first?.inlinePresentationIntent == .stronglyEmphasized)
    let links = readableNotes("[a](https://x/a) [b](file:///Applications) [c](notes.html) [d](ssh://x)").runs.compactMap(\.link?.absoluteString)
    #expect(links == ["https://x/a"])
    #expect(readableNotes(String(repeating: "* line\n", count: 20_000)).characters.count <= 10_000)
}

/// One broken feed would hold up the check of all apps.
@Test(arguments: ["<style>", "<", "<a "]) func readsNotesWithTagsThatAreNotClosed(tag: String) throws {
    let feed = Data("<rss><channel><item><shortVersionString>2.0</shortVersionString><description><![CDATA[\(String(repeating: tag, count: 20_000))]]></description></item></channel></rss>".utf8)
    let start = ContinuousClock.now
    #expect(try sparkleRelease(appcast: feed)?.version == "2.0")
    #expect(start.duration(to: .now) < .seconds(2))
}
