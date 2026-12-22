import Darwin
import Foundation
import Virtualization

/// Host end of the guest agent's virtio-vsock connection. Reads and writes the
/// socket only. It never starts a process on the Mac.
final class VsockSession: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    let listener = VZVirtioSocketListener()

    override init() {
        super.init()
        listener.delegate = self
    }

    func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection, from socketDevice: VZVirtioSocketDevice) -> Bool {
        let duped = dup(connection.fileDescriptor)
        guard duped >= 0 else { return false }
        let flags = fcntl(duped, F_GETFL)
        _ = fcntl(duped, F_SETFL, flags | O_NONBLOCK)
        lock.lock()
        if fd >= 0 { close(fd) }
        fd = duped
        lock.unlock()
        return true
    }

    func roundTrip(_ request: Data, timeout: TimeInterval) async throws -> String {
        let fd = currentFileDescriptor()
        guard fd >= 0 else {
            throw VMError.unavailable("the guest agent is not connected, so Heron will not run this on the host")
        }
        return try await Task.detached { [request] in
            try Self.exchange(fd: fd, request: request, timeout: timeout)
        }.value
    }

    private func currentFileDescriptor() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    private static func exchange(fd: Int32, request: Data, timeout: TimeInterval) throws -> String {
        var sent = 0
        while sent < request.count {
            let n: Int = request.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: sent), request.count - sent)
            }
            if n < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw VMError.unavailable("could not write to the guest agent")
            }
            if n == 0 { throw VMError.unavailable("could not write to the guest agent") }
            sent += n
        }
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var collected = Data()
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let wait = Int32(min(500, max(1, deadline.timeIntervalSinceNow * 1000)))
            let ready = poll(&pfd, 1, wait)
            if ready == 0 { continue }
            if ready < 0 { throw VMError.unavailable("the guest agent connection failed") }
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n == 0 { break }
            if n < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw VMError.unavailable("could not read from the guest agent")
            }
            collected.append(buffer, count: n)
            if collected.count > 8_000_000 { throw VMError.rejected("guest frame is too large") }
            if let text = String(data: collected, encoding: .utf8), text.contains("\"stream\":\"exit\"") || text.contains("\"stream\": \"exit\"") {
                return text
            }
        }
        throw VMError.unavailable("the guest agent timed out, so Heron will not run this on the host")
    }
}
