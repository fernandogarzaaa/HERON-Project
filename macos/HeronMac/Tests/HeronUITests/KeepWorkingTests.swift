import XCTest
import HeronCore
@testable import HeronUI

@MainActor
private final class FakeSystem: KeepWorkingSystem {
    var isPluggedIn = true
    var opensAtLogin = false
    var awake = false
    var refusal: Error?
    private var changed: (@MainActor () -> Void)?
    func onPowerChange(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
    func holdAwake(_ on: Bool) { awake = on }
    func setOpensAtLogin(_ on: Bool) throws {
        if let refusal { throw refusal }
        opensAtLogin = on
    }
    func openLoginItems() {}
    func plug(_ on: Bool) { isPluggedIn = on; changed?() }
}

@MainActor
final class KeepWorkingTests: XCTestCase {
    func testTheSwitchKeepsAPluggedInMacAwakeAndOpensHeronAtLogin() async throws {
        let client = PreviewCoreClient()
        let system = FakeSystem()
        let store = KeepWorkingStore(client: client, system: system)
        await store.load()
        XCTAssertFalse(store.isOn, "off until the owner turns it on")
        XCTAssertFalse(system.awake)

        await store.set(true)
        XCTAssertTrue(store.isOn && store.opensAtLogin && system.awake)
        let saved = try await client.settings().keepWorking
        XCTAssertTrue(saved, "the core has it, so its teams go on after a restart")

        system.plug(false)
        XCTAssertFalse(system.awake, "an unplugged Mac may sleep")
        XCTAssertFalse(store.isHoldingAwake)
        system.plug(true)
        XCTAssertTrue(system.awake)

        await store.set(false)
        XCTAssertFalse(store.isOn || system.awake || system.opensAtLogin)
        system.plug(true)
        XCTAssertFalse(system.awake, "off stays off")
    }

    func testItIsOnAgainAfterHeronOpens() async throws {
        let client = PreviewCoreClient()
        try await client.setKeepWorking(true)
        let system = FakeSystem()
        let store = KeepWorkingStore(client: client, system: system)
        await store.load()
        XCTAssertTrue(store.isOn && system.awake)
        XCTAssertFalse(store.opensAtLogin, "a login item the owner removed is not put back, and the screen says so")
    }

    func testARefusedLoginItemStillKeepsTheMacAwakeAndSaysWhy() async {
        let system = FakeSystem()
        system.refusal = CoreError.failed("not allowed")
        let store = KeepWorkingStore(client: PreviewCoreClient(), system: system)
        await store.set(true)
        XCTAssertTrue(store.isOn && system.awake)
        XCTAssertEqual(store.error?.contains("Login Items"), true)
    }
}
