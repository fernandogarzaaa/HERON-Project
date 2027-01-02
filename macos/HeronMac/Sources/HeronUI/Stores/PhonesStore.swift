import Foundation
import HeronCore
import Observation

/// Settings › iPhone: the paired phones, and the code a new one scans.
@MainActor
@Observable
public final class PhonesStore {
    public let client: any CoreClientProtocol
    public private(set) var listing: PhoneListing?
    /// The code on screen. Nil when no phone is being paired.
    public private(set) var code: PairingCode?
    /// The phone that just scanned the code.
    public private(set) var added: PairedPhone?
    public private(set) var error: String?
    public private(set) var working = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        do {
            let new = try await client.pairedPhones()
            if code != nil, let old = listing, let phone = new.phones.first(where: { p in !old.phones.contains { $0.id == p.id } }) {
                // The code is used up.
                added = phone
                code = nil
            }
            listing = new
        } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    /// Keep the list up to date while Settings › iPhone is open: a phone's new key waits only minutes.
    public func watch(every pause: Duration = .seconds(2)) async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(for: pause)
            // While a code is on screen, `waitForPhone` looks.
            if code == nil, let new = try? await client.pairedPhones(), code == nil { listing = new }
        }
    }

    public func pair() async {
        guard !working else { return }
        working = true
        defer { working = false }
        (error, added) = (nil, nil)
        // First, so a phone that comes in can be told from the ones already here.
        await load()
        guard error == nil else { return }
        do { code = try await client.pairingCode() } catch { self.error = describe(error) }
    }

    /// Watch for the phone while the code is on screen. Ends when it came, or when the code is over.
    public func waitForPhone(every pause: Duration = .seconds(1), now: () -> Date = { Date() }) async {
        while let shown = code, !Task.isCancelled {
            if now().timeIntervalSince1970 >= shown.until {
                code = nil
                error = "The code ran out. Pair again for a new one."
                return
            }
            await load()
            if code != nil { try? await Task.sleep(for: pause) }
        }
    }

    public func cancel() async {
        code = nil
        do { try await client.stopPairing() } catch { self.error = describe(error) }
    }

    /// The six numbers on the phone, typed here by the owner. True when they were right.
    @discardableResult
    public func confirm(_ phone: PairedPhone, digits: String) async -> Bool {
        guard !working else { return false }
        working = true
        defer { working = false }
        (error, added) = (nil, nil)
        var right = false
        do {
            try await client.confirmPhone(id: phone.id, digits: digits)
            right = true
        } catch { self.error = describe(error) }
        await load()
        return right
    }

    public func stopApproving(_ phone: PairedPhone) async {
        (error, added) = (nil, nil)
        do { try await client.stopPhoneApproving(id: phone.id) } catch { self.error = describe(error) }
        await load()
    }

    public func remove(_ phone: PairedPhone) async {
        (error, added) = (nil, nil)
        do { try await client.removePhone(id: phone.id) } catch { self.error = describe(error) }
        await load()
    }
}
