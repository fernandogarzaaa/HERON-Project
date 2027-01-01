import Foundation
import HeronAvatar
import HeronPlaces
#if os(iOS)
import SwiftUI
import UIKit
#endif
import XCTest
#if canImport(RealityKit) && os(macOS)
import RealityKit
#endif
@testable import HeronPhone

final class VisitTests: XCTestCase {
    #if os(iOS)
    @MainActor
    func testLakeCanvasUnmountsOnVisitsAndReturnsToTheSameWorld() async throws {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        func stage(_ visit: VisitPlace) -> LakeStage {
            LakeStage(world: world, sky: .day, place: HeronPlace(), still: true, visit: visit, tapped: { _ in })
        }
        func canvases(in view: UIView) -> Int {
            if view is LakeCanvas { return 1 }
            return view.subviews.reduce(0) { $0 + canvases(in: $1) }
        }
        let host = UIHostingController(rootView: stage(.lake))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isUserInteractionEnabled = false
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let office = VisitPlace(kind: .office, id: "loft")
        let deck = VisitPlace(kind: .outdoor, id: "deck")
        let visits: [(VisitPlace, Int)] = [
            (.lake, 1), (office, 0), (deck, 0), (.lake, 1), (office, 0),
            (LakeHome.stage(office, caller: "heron", mainBody: "heron", panel: nil), 0),
            (LakeHome.stage(office, caller: "oak", mainBody: "heron", panel: nil), 1),
            (LakeHome.stage(office, caller: nil, mainBody: "heron", panel: nil), 0),
            (LakeHome.stage(office, caller: "heron", mainBody: "bear", panel: nil), 1),
            (LakeHome.stage(office, caller: nil, mainBody: "bear", panel: nil), 0),
            (.lake, 1)
        ]
        for (visit, expected) in visits {
            host.rootView = stage(visit)
            for _ in 0..<50 {
                window.layoutIfNeeded()
                host.view.layoutIfNeeded()
                if canvases(in: host.view) == expected { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(canvases(in: host.view), expected, visit.id)
            if expected == 1 { XCTAssertTrue(world.still, visit.id) } else { world.still = false }
        }
    }
    #endif

    func testSevenOfficeRoomsMatchTheMacStyles() {
        XCTAssertEqual(VisitCatalog.officeOrder, VisitCatalog.offices.map(\.id))
        XCTAssertEqual(VisitCatalog.offices.count, 7)
        XCTAssertEqual(Set(VisitCatalog.officeOrder), ["lakeside", "cabin", "loft", "garden", "seaside", "space", "snowday"])
    }

    @MainActor
    func testOfficePlannerKnowsTheSameSevenRooms() {
        let keys = OfficePlanner.shared.choices.styles.map(\.key)
        XCTAssertEqual(Set(keys), Set(VisitCatalog.officeOrder))
        for key in VisitCatalog.officeOrder {
            let plan = OfficePlanner.shared.style(OfficePlanner.shared.first, key, furniture: true)
            XCTAssertEqual(plan.style, key)
            XCTAssertNotNil(OfficePlanner.shared.build(plan, rows: 2, night: false), key)
        }
    }

    func testUnknownVisitsFallBackToTheLake() {
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .office, id: "attic")), .lake)
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .outdoor, id: "pool")), .lake)
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .office, id: "loft")), VisitPlace(kind: .office, id: "loft"))
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .outdoor, id: "terrace")), VisitPlace(kind: .outdoor, id: "terrace"))
    }

    func testClosingTravelKeepsTheOutdoorFloor() {
        let terrace = VisitPlace(kind: .outdoor, id: "terrace")
        XCTAssertEqual(VisitTravel.kept(saved: .lake, tried: terrace), terrace)
        XCTAssertEqual(VisitTravel.kept(saved: terrace, tried: nil), terrace)
        XCTAssertEqual(VisitTravel.kept(saved: .lake, tried: VisitPlace(kind: .office, id: "loft")).id, "loft")
        XCTAssertEqual(VisitTravel.kept(saved: terrace, tried: .lake), .lake)
    }

    func testGroundIsNeverTheCircularPool() {
        XCTAssertFalse(StageGround.water.usesCircularPool)
        XCTAssertFalse(StageGround.indoor.usesCircularPool)
        XCTAssertFalse(StageGround.outdoor.usesCircularPool)
        XCTAssertEqual(VisitCatalog.ground(visit: .lake, place: HeronPlace()), .water)
        var snow = HeronPlace()
        snow.scene = "snow"
        XCTAssertEqual(VisitCatalog.ground(visit: .lake, place: snow), .outdoor)
        XCTAssertEqual(VisitCatalog.ground(visit: VisitPlace(kind: .office, id: "cabin"), place: HeronPlace()), .indoor)
        XCTAssertEqual(VisitCatalog.ground(visit: VisitPlace(kind: .outdoor, id: "deck"), place: HeronPlace()), .outdoor)
        XCTAssertEqual(VisitCatalog.outdoors.count, 6)
        XCTAssertTrue(VisitCatalog.outdoors.allSatisfy { $0.finish != .glass })
    }

    func testTravelAndDressUpSurviveARelaunch() throws {
        let settings = UserDefaults(suiteName: "heron-visit-\(UUID().uuidString)")!
        let computer = "mac-one"
        XCTAssertEqual(VisitStore.loadVisit(computer: computer, settings: settings), .lake)
        VisitStore.saveVisit(VisitPlace(kind: .office, id: "seaside"), computer: computer, settings: settings)
        XCTAssertEqual(VisitStore.loadVisit(computer: computer, settings: settings).id, "seaside")

        var worn = StageWardrobe()
        worn.look.hat = "cap"
        worn.look.wear = "scarf"
        worn.finish = .anodized
        VisitStore.saveWardrobe(worn, computer: computer, settings: settings)
        let again = VisitStore.loadWardrobe(computer: computer, settings: settings)
        XCTAssertEqual(again.look.hat, "cap")
        XCTAssertEqual(again.finish, .anodized)

        VisitStore.saveVisit(VisitPlace(kind: .outdoor, id: "plaza"), computer: computer, settings: settings)
        XCTAssertEqual(VisitStore.loadVisit(computer: computer, settings: settings).kind, .outdoor)
        VisitStore.forget(computer: computer, settings: settings)
        XCTAssertEqual(VisitStore.loadVisit(computer: computer, settings: settings), .lake)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: computer, settings: settings), StageWardrobe())
    }

    func testWardrobeKeepsMacLookLists() throws {
        var worn = StageWardrobe()
        worn.look.body = "dragon"
        worn.look.hat = "not-a-hat"
        worn.look.glasses = "round"
        let clean = StageWardrobe.clean(worn)
        XCTAssertEqual(clean.look.hat, "none")
        XCTAssertEqual(clean.look.glasses, "round")
        let data = try JSONEncoder().encode(clean)
        XCTAssertEqual(try JSONDecoder().decode(StageWardrobe.self, from: data), clean)
    }

    func testPBRFinishesStayInRange() {
        for finish in PBRFinish.allCases {
            XCTAssertGreaterThanOrEqual(finish.roughness, 0)
            XCTAssertLessThanOrEqual(finish.roughness, 1)
            XCTAssertGreaterThanOrEqual(finish.metallic, 0)
            XCTAssertLessThanOrEqual(finish.metallic, 1)
        }
        XCTAssertEqual(PBRFinish.glass.opacity, 0.28, accuracy: 0.001)
        XCTAssertEqual(PBRFinish.glass.figureOpacity, 0.78, accuracy: 0.001)
        XCTAssertEqual(PBRFinish.anodized.metallic, 0.92, accuracy: 0.001)
        XCTAssertEqual(PBRFinish.ceramic.clearcoat, 0.55, accuracy: 0.001)
        XCTAssertGreaterThan(PBRFinish.glass.specular, PBRFinish.satin.specular)
        XCTAssertGreaterThan(PBRFinish.satin.specular, PBRFinish.matte.specular)
        XCTAssertGreaterThan(PBRFinish.glass.rim, PBRFinish.matte.rim)
        XCTAssertGreaterThan(PBRFinish.matte.subsurface, PBRFinish.anodized.subsurface)
        XCTAssertEqual(Set(PBRFinish.allCases.map { "\($0.rim)-\($0.subsurface)" }).count, PBRFinish.allCases.count)
        XCTAssertEqual(PBRFinish.inferred(kind: "water", color: .sky), .glass)
        XCTAssertEqual(PBRFinish.inferred(kind: "box", color: OfficeColor(0x4A5563)), .anodized)
    }

    func testMetalLibraryNamesEverySurface() {
        XCTAssertTrue(VisitMetal.isWhole)
        XCTAssertEqual(VisitMetal.names.count, 6)
        XCTAssertFalse(VisitMetal.source.contains("heronDreamWorksFeather"))
        XCTAssertTrue(VisitMetal.source.contains("heronFrostedGlass"))
        XCTAssertTrue(VisitMetal.source.contains("heronAnodizedAluminum"))
        XCTAssertTrue(VisitMetal.source.contains("heronContactShadow"))
        XCTAssertTrue(VisitMetal.source.contains("heronVisitPost"))
        XCTAssertTrue(VisitMetal.source.contains("heronShoulder"))
    }

    func testVisitAssetsLoadFromTheBundle() throws {
        for file in VisitAssets.required {
            let url = try XCTUnwrap(VisitAssets.url(file), file)
            let data = try Data(contentsOf: url)
            XCTAssertFalse(data.isEmpty, file)
        }
        XCTAssertFalse(VisitAssets.required.contains(where: { $0.contains("cyber") || $0.contains("shanghai") || $0.contains("skyline") }))
    }

    func testBundledUsdzEntriesAreAlignedStoredAndMetered() throws {
        let folder = try XCTUnwrap(VisitAssets.url("heron_dreamworks.usdz")).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "usdz" }
        let models = VisitAssets.required.filter { $0.hasSuffix(".usdz") }
        XCTAssertFalse(models.isEmpty)
        XCTAssertTrue(Set(files.map(\.lastPathComponent)).isSuperset(of: models))
        for url in files {
            let data = try Data(contentsOf: url)
            let entries = try usdzEntries(data, file: url.lastPathComponent)
            XCTAssertFalse(entries.isEmpty, url.lastPathComponent)
            XCTAssertTrue(entries[0].name.hasSuffix(".usdc") || entries[0].name.hasSuffix(".usda"), url.lastPathComponent)
            XCTAssertGreaterThan(entries[0].size, 256, url.lastPathComponent)
            for entry in entries {
                XCTAssertEqual(entry.method, 0, "\(url.lastPathComponent) \(entry.name) must be ZIP_STORED")
                XCTAssertEqual(entry.dataOffset % 64, 0, "\(url.lastPathComponent) \(entry.name) data offset \(entry.dataOffset)")
                XCTAssertGreaterThan(entry.size, 0, entry.name)
            }
            let layer = try XCTUnwrap(entries.first { $0.name.hasSuffix(".usdc") || $0.name.hasSuffix(".usda") })
            let payload = data.subdata(in: layer.dataOffset..<(layer.dataOffset + layer.size))
            XCTAssertNotNil(payload.range(of: Data("metersPerUnit".utf8)), "\(url.lastPathComponent) must author metersPerUnit")
            if url.lastPathComponent == "heron_dreamworks.usdz" {
                for part in ["eyeWhite", "iris", "pupil", "catchlight", "buckle"] {
                    XCTAssertNotNil(payload.range(of: Data(part.utf8)), part)
                }
            }
            XCTAssertGreaterThan(payload.count, 512, url.lastPathComponent)
        }
    }

    private struct UsdzEntry {
        var name: String
        var method: UInt16
        var dataOffset: Int
        var size: Int
    }

    private func usdzEntries(_ data: Data, file: String) throws -> [UsdzEntry] {
        var entries: [UsdzEntry] = []
        var offset = 0
        while offset + 30 <= data.count, data[offset] == 0x50, data[offset + 1] == 0x4b, data[offset + 2] == 0x03, data[offset + 3] == 0x04 {
            let method = UInt16(data[offset + 8]) | UInt16(data[offset + 9]) << 8
            let flags = UInt16(data[offset + 6]) | UInt16(data[offset + 7]) << 8
            let size = Int(UInt32(data[offset + 18]) | UInt32(data[offset + 19]) << 8 | UInt32(data[offset + 20]) << 16 | UInt32(data[offset + 21]) << 24)
            let nameLen = Int(UInt16(data[offset + 26]) | UInt16(data[offset + 27]) << 8)
            let extraLen = Int(UInt16(data[offset + 28]) | UInt16(data[offset + 29]) << 8)
            let nameStart = offset + 30
            let dataOffset = nameStart + nameLen + extraLen
            XCTAssertLessThanOrEqual(dataOffset + size, data.count, file)
            let name = String(decoding: data[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            entries.append(UsdzEntry(name: name, method: method, dataOffset: dataOffset, size: size))
            offset = dataOffset + size
            if flags & 0x8 != 0 {
                if offset + 4 <= data.count, data[offset] == 0x50, data[offset + 1] == 0x4b, data[offset + 2] == 0x07, data[offset + 3] == 0x08 {
                    offset += 16
                } else {
                    offset += 12
                }
            }
        }
        return entries
    }

    func testVoiceAmplitudeDrivesTheBeak() {
        VisitVoice.setVoiceAmplitude(0.8)
        XCTAssertEqual(VisitVoice.amplitude, 0.8, accuracy: 0.001)
        XCTAssertEqual(VisitVoice.beakOpen, 0.144, accuracy: 0.001)
        VisitVoice.setVoiceAmplitude(4)
        XCTAssertEqual(VisitVoice.amplitude, 1)
        VisitVoice.setVoiceAmplitude(-1)
        XCTAssertEqual(VisitVoice.amplitude, 0)
        XCTAssertEqual(VisitVoice.beakOpen, 0)
    }

    func testHeronUsdzKeepsItsEmbeddedTextures() throws {
        let url = try XCTUnwrap(VisitAssets.url("heron_dreamworks.usdz"))
        let data = try Data(contentsOf: url)
        let entries = try usdzEntries(data, file: "heron_dreamworks.usdz")
        XCTAssertTrue(entries.contains { $0.name.hasSuffix("_albedo.png") || $0.name.hasSuffix("_albedo.jpg") })
        XCTAssertTrue(entries.contains { $0.name.contains("scarf") })
        XCTAssertGreaterThan(entries.count, 20)
        #if canImport(RealityKit) && os(macOS)
        let loaded = try Entity.load(contentsOf: url)
        XCTAssertFalse(loaded.children.isEmpty)
        #endif
    }

    func testDaylightBucketsFollowTheClock() {
        XCTAssertEqual(VisitDaylight.at(hour: 8), .morning)
        XCTAssertEqual(VisitDaylight.at(hour: 13), .midday)
        XCTAssertEqual(VisitDaylight.at(hour: 17), .golden)
        XCTAssertEqual(VisitDaylight.at(hour: 21), .evening)
        XCTAssertGreaterThan(VisitDaylight.midday.sunElevation, VisitDaylight.golden.sunElevation)
    }

    @MainActor
    func testCrownSitsAboveTheHeadTop() throws {
        var worn = StageWardrobe()
        worn.look.hat = "crown"
        XCTAssertEqual(StageWardrobe.clean(worn).look.hat, "crown")
        XCTAssertTrue(VisitDressing.crownClearsHead(crownY: VisitDressing.crownWorldY))
        XCTAssertEqual(VisitDressing.headTopY, 1.2311, accuracy: 0.0001)
        XCTAssertEqual(VisitDressing.headCenterZ, 0.04, accuracy: 0.0001)
        XCTAssertTrue(AgentLook.hats.contains("crown"))
        XCTAssertGreaterThan(VisitDressing.scarfTailZ, VisitDressing.bellyFrontZ)
        XCTAssertGreaterThan(VisitDressing.scarfMajorRadius, VisitDressing.neckRadius)
        XCTAssertGreaterThan(VisitDressing.scarfMinorY, VisitDressing.scarfMinorRadius)
        #if canImport(RealityKit) && os(macOS)
        let url = try XCTUnwrap(VisitAssets.url("heron_dreamworks.usdz"))
        let loaded = try Entity.load(contentsOf: url)
        let head = try XCTUnwrap(loaded.findEntity(named: "head"))
        let skull = head.findEntity(named: "mesh") ?? head
        let headTop = skull.visualBounds(relativeTo: loaded).max.y
        XCTAssertGreaterThanOrEqual(VisitDressing.crownWorldY + 0.001, headTop)
        XCTAssertTrue(VisitDressing.crownClearsHead(crownY: VisitDressing.crownWorldY, headTopY: headTop))
        var crowned = AgentLook()
        crowned.hat = "crown"
        let figure = RealityFigure.make(StageWardrobe(look: crowned))
        let crown = try XCTUnwrap(figure.findEntity(named: "hat:crown"))
        XCTAssertFalse(crown.children.isEmpty)
        let crownTop = crown.visualBounds(relativeTo: figure).max.y
        XCTAssertGreaterThan(crownTop, headTop)
        XCTAssertGreaterThan(crown.position.y, headTop - 0.001)
        #endif
    }

    @MainActor
    func testDressUpFinishesPaintDistinctFigureMaterials() throws {
        XCTAssertEqual(PBRFinish.allCases.map(\.rawValue), ["matte", "satin", "wood", "ceramic", "anodized", "glass"])
        #if canImport(RealityKit) && os(macOS)
        var signatures: [String] = []
        var look = AgentLook()
        look.hat = "none"
        for finish in PBRFinish.allCases {
            let figure = RealityFigure.make(StageWardrobe(look: look, finish: finish))
            RealityFigure.paint(figure, wardrobe: StageWardrobe(look: look, finish: finish))
            let sample = try XCTUnwrap(plumagePBR(figure), finish.rawValue)
            XCTAssertEqual(sample.roughness, finish.plumageRoughness, accuracy: 0.03, finish.rawValue)
            XCTAssertEqual(sample.metallic, finish.metallic, accuracy: 0.03, finish.rawValue)
            XCTAssertEqual(sample.clearcoat, min(finish.clearcoat, 0.18), accuracy: 0.03, finish.rawValue)
            signatures.append("\(sample.roughness)-\(sample.metallic)-\(sample.clearcoat)")
        }
        XCTAssertEqual(Set(signatures).count, PBRFinish.allCases.count)
        #endif
    }

    #if canImport(RealityKit) && os(macOS)
    private struct FigurePBR {
        var roughness: Float
        var metallic: Float
        var clearcoat: Float
    }

    private func plumagePBR(_ entity: Entity) -> FigurePBR? {
        let name = entity.name.lowercased()
        let skip = ["eye", "pupil", "iris", "catchlight", "scarf", "strap", "buckle", "hat", "beak", "foot", "leg", "contact-shadow"].contains { name.contains($0) }
        if !skip, let model = entity.components[ModelComponent.self] {
            for material in model.materials {
                if let pbr = material as? PhysicallyBasedMaterial {
                    return FigurePBR(roughness: pbr.roughness.scale, metallic: pbr.metallic.scale, clearcoat: pbr.clearcoat.scale)
                }
            }
        }
        for child in entity.children {
            if let found = plumagePBR(child) { return found }
        }
        return nil
    }
    #endif

    func testSpringsTrailAndSettle() {
        var trail = VisitTrail()
        for _ in 0..<30 { trail.step(headYaw: 0.6, hop: 0.2, dt: 1 / 60) }
        XCTAssertLessThan(trail.crest.value, 0)
        XCTAssertLessThan(trail.scarf.value, 0)
        for _ in 0..<180 { trail.step(headYaw: 0, hop: 0, dt: 1 / 60) }
        XCTAssertEqual(trail.crest.value, 0, accuracy: 0.05)
        XCTAssertEqual(trail.scarf.value, 0, accuracy: 0.05)
    }
}
