import Darwin
import Foundation
import Virtualization

/// Host end of the guest agent's virtio-vsock connection. Reads and writes the
/// socket only. It never starts a process on the Mac.
final class VsockSession: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    /// Counts connections, so a failed request never closes a newer one.
    private var connection = 0
    /// One request at a time: the agent answers in order on one socket.
    private let queue = DispatchQueue(label: "heron.vm.agent")
    let listener = VZVirtioSocketListener()

    override init() {
        super.init()
        listener.delegate = self
    }

    deinit {
        if fd >= 0 { close(fd) }
    }

    func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection, from socketDevice: VZVirtioSocketDevice) -> Bool {
        let duped = dup(connection.fileDescriptor)
        guard duped >= 0 else { return false }
        adopt(duped)
        return true
    }

    /// Takes over a connected socket and closes the one before it.
    func adopt(_ socket: Int32) {
        _ = fcntl(socket, F_SETFL, fcntl(socket, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        _ = setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        lock.lock()
        defer { lock.unlock() }
        if fd >= 0 { close(fd) }
        fd = socket
        connection += 1
    }

    /// Sends one request and returns the frames that carry its `id`, up to and including the exit frame.
    func roundTrip(_ request: Data, id: String, timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try self.exchange(request, id: id, timeout: timeout))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func exchange(_ request: Data, id: String, timeout: TimeInterval) throws -> String {
        // A copy, so a new connection that arrives meanwhile can't change what this request reads.
        let (socket, number) = current()
        guard socket >= 0 else {
            throw VMError.unavailable("the guest agent is not connected, so Heron will not run this on the host")
        }
        defer { close(socket) }
        let deadline = Date().addingTimeInterval(timeout)
        do {
            try Self.write(request, to: socket, deadline: deadline)
            return try Self.read(id: id, from: socket, deadline: deadline)
        } catch {
            // The rest of this answer may still be on its way. The agent connects again when it sees the end.
            shutdown(socket, SHUT_RDWR)
            drop(number)
            throw error
        }
    }

    private func current() -> (Int32, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (fd >= 0 ? dup(fd) : -1, connection)
    }

    private func drop(_ number: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard number == connection, fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    /// Waits until the socket is ready for `events`, or throws at the deadline.
    private static func wait(_ socket: Int32, _ events: Int32, deadline: Date) throws {
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw VMError.unavailable("the guest agent timed out, so Heron will not run this on the host") }
            var pfd = pollfd(fd: socket, events: Int16(events), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(500, max(1, left * 1000))))
            if ready > 0 { return }
            if ready < 0, errno != EINTR { throw VMError.unavailable("the guest agent connection failed") }
        }
    }

    private static func write(_ request: Data, to socket: Int32, deadline: Date) throws {
        var sent = 0
        while sent < request.count {
            try wait(socket, POLLOUT, deadline: deadline)
            let n: Int = request.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(socket, base.advanced(by: sent), request.count - sent)
            }
            if n > 0 {
                sent += n
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                throw VMError.unavailable("could not write to the guest agent")
            }
        }
    }

    private static func read(id: String, from socket: Int32, deadline: Date) throws -> String {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var pending = Data()
        var total = 0
        var transcript = ""
        while true {
            try wait(socket, POLLIN, deadline: deadline)
            let n = buffer.withUnsafeMutableBytes { Darwin.read(socket, $0.baseAddress, $0.count) }
            if n == 0 { throw VMError.unavailable("the guest agent closed the connection") }
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                throw VMError.unavailable("could not read from the guest agent")
            }
            total += n
            if total > 8_000_000 { throw VMError.rejected("guest frame is too large") }
            pending.append(contentsOf: buffer[0..<n])
            while let end = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<end])
                pending = Data(pending[pending.index(after: end)...])
                // Frames of an earlier request that was given up on are skipped.
                guard let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any], frame["id"] as? String == id else { continue }
                transcript += String(decoding: line, as: UTF8.self) + "\n"
                if frame["stream"] as? String == "exit" { return transcript }
            }
        }
    }
}
