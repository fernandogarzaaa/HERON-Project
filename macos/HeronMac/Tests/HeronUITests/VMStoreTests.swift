import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class VMStoreTests: XCTestCase {
    func test_theControlsShowTheVMAsItIs() async throws {
        let backend = MockVMBackend()
        _ = try await backend.create(VMCreateSpec(resources: VMResources(cpu: 2, memoryMib: 2048, diskGib: 32)))
        let store = VMStore(backend: backend, workspace: "")
        XCTAssertFalse(store.diskIsFixed)
        await store.refresh()
        XCTAssertEqual([store.cpu, store.memoryGiB, store.diskGiB], [2, 2, 32])
        XCTAssertTrue(store.diskIsFixed)
        XCTAssertFalse(store.canCreate)

        // A choice that was not applied yet stays through other actions.
        store.cpu = 6
        await store.boot()
        XCTAssertEqual(store.cpu, 6)
        await store.stop()
        await store.applyResources()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.selected?.resources, VMResources(cpu: 6, memoryMib: 2048, diskGib: 32))
    }

    func test_aNewVMTakesTheChosenDisk() async throws {
        let store = VMStore(backend: MockVMBackend(), workspace: "")
        await store.refresh()
        XCTAssertTrue(store.canCreate)
        store.diskGiB = 64
        await store.create()
        XCTAssertEqual(store.selected?.resources.diskGib, 64)
        XCTAssertFalse(store.canCreate)
    }
}
