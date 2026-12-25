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

    func roundTrip(_ request: Data, id: String, timeout: TimeInterval) async throws -> String {
        let fd = currentFileDescriptor()
        guard fd >= 0 else {
            throw VMError.unavailable("the guest agent is not connected, so Heron will not run this on the host")
        }
        do {
            return try await Task.detached { [request] in
                try Self.exchange(fd: fd, request: request, id: id, timeout: timeout)
            }.value
        } catch {
            // The rest of that answer may still come. The guest connects again, with nothing left over.
            hangUp(fd)
            throw error
        }
    }

    private func hangUp(_ failed: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard fd == failed else { return }
        close(failed)
        fd = -1
    }

    private func currentFileDescriptor() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    private static func exchange(fd: Int32, request: Data, id: String, timeout: TimeInterval) throws -> String {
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
        var reply = GuestReply(id: id)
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
            if let transcript = try reply.add(Data(buffer[0..<n])) { return transcript }
        }
        throw VMError.unavailable("the guest agent timed out, so Heron will not run this on the host")
    }
}

/// Collects the guest's answer to one request. Lines that answer another request are left out.
struct GuestReply {
    let id: String
    private var unfinished = Data()
    private var lines: [String] = []
    private var size = 0

    init(id: String) { self.id = id }

    /// The whole answer, once its last line is in.
    mutating func add(_ data: Data) throws -> String? {
        size += data.count
        if size > 8_000_000 { throw VMError.rejected("guest frame is too large") }
        unfinished.append(data)
        while let end = unfinished.firstIndex(of: 0x0A) {
            let line = Data(unfinished[unfinished.startIndex..<end])
            unfinished = Data(unfinished[unfinished.index(after: end)...])
            guard let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  frame["id"] as? String == id else { continue }
            lines.append(String(decoding: line, as: UTF8.self))
            if frame["stream"] as? String == "exit" { return lines.joined(separator: "\n") + "\n" }
        }
        return nil
    }
}
