import XCTest
import SwiftUI
@testable import HeronLake

/// The shared lake: what it reads from the core, its colours, and that every kind of day draws.
final class HeronLakeTests: XCTestCase {
    private let seasons = ["spring", "summer", "autumn", "winter", "dry", "rainy"], weathers = ["clear", "clouds", "rain", "snow", "fog", "rainbow"]

    func test_everyPictureIsThere() throws {
        let art = try JSONDecoder().decode(LakePictures.self, from: Data(LakeFile.pictures.utf8))
        for season in seasons {
            XCTAssertNotNil(art.land[season], season)
            XCTAssertFalse(try XCTUnwrap(art.island[season], season).isEmpty)
        }
        for weather in weathers { XCTAssertNotNil(art.air[weather], weather) }
        for id in ["lilies", "lantern", "boat", "hut", "balloon", "rod", "book"] { XCTAssertNotNil(art.grown[id], id) }
        for id in ["duck", "duckling", "otter", "turtle", "deer", "owl"] { XCTAssertNotNil(art.visitors[id], id) }
        for shape in (Array(art.island.values) + Array(art.grown.values) + Array(art.visitors.values)).joined() {
            XCTAssertFalse(shape.path.isEmpty)
            XCTAssertLessThan(shape.path.boundingRect.width, 200)
        }
        XCTAssertEqual(LakeSky.allCases.compactMap { art.light[$0.rawValue] }.count, 4)
        XCTAssertEqual(LakeSky.allCases.compactMap { art.dull[$0.rawValue] }.count, 4)
    }

    func test_anOutlineIsReadAsWritten() {
        let line = LakeOutline.path("M1 2 L3 -4 5.5 6 Z")
        XCTAssertEqual(line.boundingRect, CGRect(x: 1, y: -4, width: 4.5, height: 10))
        XCTAssertEqual(LakeOutline.path("O 10 20 4 3").boundingRect, CGRect(x: 6, y: 17, width: 8, height: 6))
        XCTAssertTrue(LakeOutline.path("").isEmpty)
    }

    func test_theCoresAnswerIsRead() throws {
        let day = try JSONDecoder().decode(LakeDay.self, from: Data(#"""
        {"season":"winter","season_name":"Winter","weather":"snow","weather_name":"Snow","why":"Six meetings and two late tasks.",
         "visitors":[{"id":"ducks","count":3,"name":"A duck with three ducklings","why":"Three meetings are left."}],"wind":0.5,"place":"north",
         "choices":{"place":null,"cheerful":false,"small_talk":true},
         "focus":{"until":null,"minutes":null,"today":1,"days":2,"grown":[{"id":"lilies","name":"Water lilies","why":"It grew."}],"next":{"name":"A lantern on the shore","days":3}}}
        """#.utf8))
        XCTAssertEqual(day.visitors.map(\.count), [3])
        XCTAssertEqual(day.focus.next?.days, 3)
        XCTAssertNil(day.focus.until)
        XCTAssertNil(day.choices.place)
        XCTAssertTrue(day.choices.smallTalk)
    }

    func test_withoutADayTheLakeIsTheOneOfTheHour() {
        for sky in LakeSky.allCases {
            let colors = LakeColors(sky: sky), own = sky.colors.map { LakeRGB($0) }
            XCTAssertEqual([colors.skyTop, colors.skyLow, colors.sunlight, colors.farHills, colors.nearHills, colors.waterUp, colors.waterDown, colors.reeds], own)
        }
    }

    func test_rainIsGreyerThanAClearDayAndAnUnknownDayIsPlain() {
        func blue(_ weather: String) -> Double {
            let c = LakeColors(sky: .day, day: LakeDay(season: "summer", weather: weather)).skyTop
            return c.b - c.r
        }
        XCTAssertLessThan(blue("rain"), blue("clouds"))
        XCTAssertLessThan(blue("clouds"), blue("clear"))
        XCTAssertEqual(LakeColors(sky: .day, day: LakeDay(season: "monsoon", weather: "hail")).skyTop, LakeRGB(LakeSky.day.colors[0]))
    }

    func test_onlySomeDaysHaveSomethingInTheAir() {
        func air(_ season: String, _ weather: String) -> Bool { LakeLife(sky: .day, day: LakeDay(season: season, weather: weather)).hasAir }
        XCTAssertTrue(air("summer", "rain") && air("winter", "snow") && air("dry", "fog"))
        XCTAssertTrue(air("spring", "clear") && air("autumn", "clear"), "petals and leaves")
        XCTAssertFalse(air("summer", "clear") || air("winter", "rainbow") || air("rainy", "clouds"))
    }

    #if os(macOS)
    /// Pictures for a reviewer when `HERON_PROOF_DIR` names a folder; otherwise it checks that each day draws.
    @MainActor
    func test_everyKindOfDayDraws() throws {
        var dir: URL?
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty { dir = URL(fileURLWithPath: path, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let grown = ["lilies", "lantern", "boat", "hut", "balloon"].map { LakeDay.Focus.Grown(id: $0) }
        let guests = [LakeDay.Visitor(id: "ducks", count: 4), .init(id: "otter"), .init(id: "turtle"), .init(id: "owl")]
        var pictures: Set<Data> = []
        for (i, (season, weather)) in zip(seasons, ["clear", "rainbow", "rain", "snow", "fog", "clouds"]).enumerated() {
            let sky = LakeSky.allCases[i % 4], day = LakeDay(season: season, weather: weather, visitors: guests, wind: 0.4, focus: .init(until: 1, days: 20, grown: grown))
            let painter = LakePainter(sky: sky, day: day, t: 40, horizon: 0.42)
            let life = LakeLife(sky: sky, day: day)
            let picture = Canvas { ctx, size in
                painter.draw(ctx, size)
                life.drawAir(ctx, in: size, line: size.height * 0.42, scale: size.width / 390)
            }
            let renderer = ImageRenderer(content: picture.frame(width: 390, height: 700))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage), png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 5_000)
            pictures.insert(png)
            if let dir { try png.write(to: dir.appendingPathComponent("lake-\(season)-\(weather)-\(sky.rawValue).png")) }
        }
        XCTAssertEqual(pictures.count, 6, "each day looks different")
    }
    #endif
}
