import Foundation

/// Agents start Patchino with this, and talk to it over standard input and output.
let agentBridge = "--mcp"

/// Waits for agents on a socket that only this user can open. A socket, because only the running app may install: two would get in each other's way,
/// and macOS gives a process that an agent starts the permissions of that agent.
@MainActor
final class AgentConnection {
    nonisolated static let isOnKey = "allowsAgents"
    nonisolated static let socket = URL.applicationSupportDirectory.appending(path: "Patchino/agents.socket")
    nonisolated static var isOn: Bool { UserDefaults.standard.bool(forKey: isOnKey) }
    private var listener: DispatchSourceRead?

    /// Starts or stops, after the switch changed.
    func update(_ server: AgentServer) {
        listener?.cancel()
        listener = nil
        guard Self.isOn else { return }
        listener = listen(at: Self.socket) { message in
            // Also ends the connections that were already open when the switch was turned off.
            guard Self.isOn else { throw CancellationError() }
            return await server.reply(to: message)
        }
    }
}

private func withAddress(of socket: URL, _ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socket.path.utf8)
    // The last byte has to stay zero.
    guard withUnsafeMutableBytes(of: &address.sun_path, { room in
        guard path.count < room.count else { return false }
        room.copyBytes(from: path)
        return true
    }) else { return -1 }
    return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}

@MainActor
func listen(at socket: URL, reply: @escaping @Sendable (Data) async throws -> Data?) -> DispatchSourceRead? {
    try? FileManager.default.createDirectory(at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Left behind by the last Patchino. Not removed when it quits, because a newer one may be using it by then.
    unlink(socket.path)
    let file = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    // Nobody can connect before listen, so the permissions are in time.
    guard file >= 0, withAddress(of: socket, { bind(file, $0, $1) }) == 0, chmod(socket.path, 0o600) == 0, Darwin.listen(file, 8) == 0 else {
        close(file)
        return nil
    }
    let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: .main)
    source.setEventHandler {
        let connection = accept(file, nil, nil)
        guard connection >= 0 else { return }
        Task.detached { await serve(connection, reply: reply) }
    }
    source.setCancelHandler { close(file) }
    source.resume()
    return source
}

/// One message per line, answered one after the other.
private func serve(_ connection: Int32, reply: (Data) async throws -> Data?) async {
    // An agent that is gone would end Patchino otherwise.
    var on: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    let file = FileHandle(fileDescriptor: connection, closeOnDealloc: true)
    // Not file.bytes, where one waiting agent holds up the others.
    let chunks = AsyncStream<Data> { stream in
        file.readabilityHandler = { file in
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = read(file.fileDescriptor, &buffer, buffer.count)
            guard count > 0 else {
                file.readabilityHandler = nil
                return stream.finish()
            }
            stream.yield(Data(buffer[..<count]))
        }
    }
    defer { file.readabilityHandler = nil }
    var received = Data()
    for await chunk in chunks {
        received.append(chunk)
        while let end = received.firstIndex(of: UInt8(ascii: "\n")) {
            let message = Data(received[..<end])
            received = Data(received[(end + 1)...])
            do {
                if let answer = try await reply(message) { try file.write(contentsOf: answer + [UInt8(ascii: "\n")]) }
            } catch { return }
        }
    }
}

/// The process an agent starts: passes everything on to the running Patchino, and starts that when needed.
func connectAgent() -> Int32 {
    func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        return 1
    }
    guard AgentConnection.isOn else { return fail("Turn on \"Let AI agents use Patchino\" in the menu bar panel of Patchino first") }
    var connection = connect(to: AgentConnection.socket)
    if connection == nil {
        // Not with NSWorkspace, which could take this process for the running Patchino.
        _ = try? Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-g", Bundle.main.bundlePath, "--args", inMenuBar])
        for _ in 1...100 where connection == nil {
            usleep(100_000)
            connection = connect(to: AgentConnection.socket)
        }
    }
    guard let connection else { return fail("Could not reach Patchino") }

    Thread.detachNewThread {
        copy(from: STDIN_FILENO, to: connection)
        // Patchino still answers what it already got.
        shutdown(connection, SHUT_WR)
    }
    copy(from: connection, to: STDOUT_FILENO)
    return 0
}

func connect(to socket: URL) -> Int32? {
    let file = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    if file >= 0, withAddress(of: socket, { Darwin.connect(file, $0, $1) }) == 0 { return file }
    close(file)
    return nil
}

private func copy(from input: Int32, to output: Int32) {
    var buffer = [UInt8](repeating: 0, count: 65536)
    while case let count = read(input, &buffer, buffer.count), count > 0 {
        var sent = 0
        while sent < count {
            let part = buffer.withUnsafeBytes { write(output, $0.baseAddress! + sent, count - sent) }
            guard part > 0 else { return }
            sent += part
        }
    }
}
