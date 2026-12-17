import Darwin
import Foundation

/// Where `stardive mcp` sends drawings. The Stardive app owns the windows; the MCP server only asks.
public protocol Overlay: Sendable {
    func send(_ request: OverlayRequest) async throws -> OverlayReply
}

/// Newline-delimited JSON over a Unix socket that only the Stardive app listens on (mode 0600).
public enum OverlaySocket {
    public static var defaultPath: String { StardiveLog.directory.appending(path: "overlay.sock").path }

    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw DesktopError("socket path too long: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return addr
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var addr = try address(path)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

public struct SocketOverlay: Overlay {
    let path: String
    let timeout: TimeInterval

    public init(path: String = OverlaySocket.defaultPath, timeout: TimeInterval = 3) {
        self.path = path
        self.timeout = timeout
    }

    public func send(_ request: OverlayRequest) throws -> OverlayReply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DesktopError("cannot open socket") }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard try OverlaySocket.withAddress(path, { connect(fd, $0, $1) }) == 0 else {
            throw DesktopError("The Stardive app isn't running, so nothing can be drawn on screen.")
        }

        let line = try JSONEncoder().encode(request) + [0x0A]
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == line.count else { throw DesktopError("lost the connection to the Stardive app") }

        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !reply.contains(0x0A) {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { throw DesktopError("the Stardive app didn't answer") }
            reply.append(contentsOf: buffer[..<n])
        }
        return try JSONDecoder().decode(OverlayReply.self, from: reply.prefix { $0 != 0x0A })
    }
}

/// The app's end of the socket. Each request line gets one reply line.
public final class OverlayServer: @unchecked Sendable {
    public let path: String
    private let listener: Int32
    private let source: DispatchSourceRead
    /// Each request with the pid of the process that sent it.
    private let handle: @Sendable (OverlayRequest, pid_t) async -> OverlayReply

    public init(path: String = OverlaySocket.defaultPath, handle: @escaping @Sendable (OverlayRequest, pid_t) async -> OverlayReply) throws {
        self.path = path
        self.handle = handle
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if Self.isLive(path) { throw DesktopError("another Stardive is already listening on \(path)") }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DesktopError("cannot open socket") }
        guard try OverlaySocket.withAddress(path, { bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw DesktopError("cannot listen on \(path): \(String(cString: strerror(errno)))")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listener = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setEventHandler { [weak self] in self?.acceptAll() }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    /// Something accepts connections at `path`: a running Stardive whose socket must not be taken over.
    static func isLive(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return (try? OverlaySocket.withAddress(path) { connect(fd, $0, $1) }) == 0
    }

    public func stop() {
        source.cancel()
        unlink(path)
    }

    deinit { stop() }

    private func acceptAll() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var peer: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &peer, &size)
            let connection = FileHandle(fileDescriptor: client, closeOnDealloc: true)
            let handle = handle
            let sender = peer
            Task.detached {
                do {
                    for try await line in connection.bytes.lines {
                        let reply: OverlayReply
                        if let request = try? JSONDecoder().decode(OverlayRequest.self, from: Data(line.utf8)) {
                            reply = await handle(request, sender)
                        } else {
                            reply = OverlayReply(error: "malformed request")
                        }
                        try connection.write(contentsOf: try JSONEncoder().encode(reply) + [0x0A])
                    }
                } catch {}
            }
        }
    }
}
