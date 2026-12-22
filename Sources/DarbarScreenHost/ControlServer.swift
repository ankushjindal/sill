// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Darwin
import Foundation

/// The control socket (plans/4.2-runner/screen-beta4-plan.md, "Contract v2" and "Contract notes"): a unix stream
/// socket, 0600, in a 0700 folder; one JSON object per line. This type only moves lines: each request line goes to
/// `onLine` (which hops to the main actor), replies come back through `ControlClient.send`. Everything here
/// runs on one serial queue, never on the main thread, so a slow client never stalls the host.
///
/// It is also the one-copy lock: a socket that answers at start means another Darbar Screen is running.
final class ControlServer: @unchecked Sendable {
    enum StartError: Error, CustomStringConvertible {
        case alreadyRunning
        case failed(String)

        var description: String {
            switch self {
            case .alreadyRunning: return "another Darbar Screen answers on the socket"
            case .failed(let why): return why
            }
        }
    }

    /// The bound path, for the exit hook (an `atexit` block can capture nothing).
    static var boundPath = ""

    let path: String
    private let queue = DispatchQueue(label: "com.chartmath.darbar.screen.control")
    private let onLine: @Sendable (ControlClient, Data) -> Void
    private let onClose: @Sendable (ControlClient) -> Void
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    init(path: String, onLine: @escaping @Sendable (ControlClient, Data) -> Void,
         onClose: @escaping @Sendable (ControlClient) -> Void) {
        self.path = path
        self.onLine = onLine
        self.onClose = onClose
    }

    /// Makes the folder (0700 when it is new), unlinks a stale socket, binds, chmods 0600, listens.
    func start() throws {
        let folder = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw StartError.failed("couldn’t make \(folder): \(error.localizedDescription)")
        }
        chmod(folder, 0o700)                                    // ours alone, also when it was there before
        if FileManager.default.fileExists(atPath: path) {
            if Self.answers(path) { throw StartError.alreadyRunning }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.failed("socket: \(String(cString: strerror(errno)))") }
        guard var address = Self.address(path) else {
            Darwin.close(fd)
            throw StartError.failed("the socket path is too long: \(path)")
        }
        let oldMask = umask(0o077)          // the socket is never group or world reachable, not even for a moment
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0 else {
            let why = String(cString: strerror(errno))
            Darwin.close(fd)
            throw StartError.failed("bind \(path): \(why)")
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            let why = String(cString: strerror(errno))
            Darwin.close(fd)
            unlink(path)
            throw StartError.failed("listen: \(why)")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        listenFD = fd
        Self.boundPath = path
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll() }
        source.resume()
        acceptSource = source
    }

    private func acceptAll() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else {                                // EAGAIN: nothing more waiting
                // out of descriptors: the waiting connection keeps the source firing, so rest a second, not spin
                if errno == EMFILE || errno == ENFILE { usleep(1_000_000) }
                return
            }
            // Replies are written blocking, with a timeout, so a client that stops reading is dropped, not waited for.
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let peer = CallerCheck.peer(of: fd)
            guard peer.uid == getuid() else {                     // 0600 already says so; never trust one check alone
                Darwin.close(fd)
                continue
            }
            let client = ControlClient(fd: fd, pid: peer.pid, trusted: CallerCheck.allowed(peer), queue: queue)
            client.start(onLine: onLine, onClose: onClose)
        }
    }

    /// Whether something accepts connections on `path` now.
    static func answers(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        guard var address = address(path) else { return false }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return rc == 0
    }

    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)                       // the rest stays zero: the terminator
        }
        return address
    }
}

/// One connection. Reads lines on the server's queue; `send` writes on it too.
final class ControlClient: @unchecked Sendable {
    /// The longest request line taken; a longer one closes the connection.
    static let maxLine = 64 * 1024

    let fd: Int32
    /// The peer's pid at connect, for the log only.
    let pid: pid_t
    /// The peer passed CallerCheck (Darbar.app, signed as this copy is).
    let trusted: Bool
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var closed = false
    private var onClose: (@Sendable (ControlClient) -> Void)?

    init(fd: Int32, pid: pid_t, trusted: Bool, queue: DispatchQueue) {
        self.fd = fd
        self.pid = pid
        self.trusted = trusted
        self.queue = queue
    }

    /// Queue only.
    func start(onLine: @escaping @Sendable (ControlClient, Data) -> Void, onClose: @escaping @Sendable (ControlClient) -> Void) {
        self.onClose = onClose
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // The source holds the client, strongly: nothing else does. (Weakly, the client was gone as soon as acceptAll
        // returned: no request was ever read or answered, and every connection stayed open. On Ankush's Mac, 22 Dec,
        // the menu said "starting…" for ever.) `shut` cancels the source, which lets the client go.
        source.setEventHandler { self.readSome(onLine) }
        source.setCancelHandler { [fd] in _ = Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    private func readSome(_ onLine: @Sendable (ControlClient, Data) -> Void) {
        guard !closed else { return }
        var chunk = [UInt8](repeating: 0, count: 8192)
        let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard n > 0 else { shut(); return }                    // 0: the peer closed; -1: an error
        buffer.append(contentsOf: chunk[0..<n])
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { onLine(self, line) }
        }
        if buffer.count > Self.maxLine { shut() }
    }

    /// Writes one line (the caller ends it with "\n"). Any thread.
    func send(_ data: Data) {
        queue.async { [self] in
            guard !closed else { return }
            let ok = data.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return true }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, base + offset, raw.count - offset)
                    if n > 0 { offset += n; continue }
                    if n < 0 && errno == EINTR { continue }
                    return false
                }
                return true
            }
            if !ok { shut() }
        }
    }

    /// Closes the connection. Any thread.
    func close() {
        queue.async { [self] in shut() }
    }

    /// Queue only.
    private func shut() {
        guard !closed else { return }
        closed = true
        source?.cancel()                                        // its cancel handler closes the descriptor
        source = nil
        onClose?(self)
        onClose = nil
    }
}
