import Foundation

public enum CompanionColorRole: Sendable, Equatable {
    case coat, outfit, crest
}

public enum CompanionAccessory: String, Sendable, CaseIterable {
    case cowboy, monocle, bowtie, scarf

    public var joint: String {
        switch self {
        case .cowboy: "brim"
        case .monocle: "head"
        case .bowtie, .scarf: "body"
        }
    }

    public var onHead: Bool { joint != "body" }

    public static func selected(by look: AgentLook) -> [Self] {
        allCases.filter {
            switch $0 {
            case .cowboy: look.hat == $0.rawValue
            case .monocle: look.glasses == $0.rawValue
            case .bowtie, .scarf: look.wear == $0.rawValue
            }
        }
    }

    public var materialNames: [String] {
        switch self {
        case .cowboy: ["Outfit", "ChestnutLeather", "LeatherPiping", "HoneyThread", "SuedeGold", "OutfitNap"]
        case .monocle: ["SuedeGold"]
        case .bowtie, .scarf: ["Outfit", "OutfitNap"]
        }
    }

    public func colorRole(at slot: Int, count: Int) -> CompanionColorRole? {
        let names: [String]
        switch (self, count) {
        case (.cowboy, 4): names = ["Outfit", "ChestnutLeather", "HoneyThread", "SuedeGold"]
        case (.bowtie, 1), (.scarf, 1): names = ["Outfit"]
        default: names = materialNames
        }
        guard names.count == count, names.indices.contains(slot) else { return nil }
        return colorRole(names[slot])
    }

    public func colorRole(_ name: String) -> CompanionColorRole? {
        name == "Outfit" || name == "OutfitNap" ? .outfit : nil
    }
}

public enum CompanionBody: String, Sendable, CaseIterable {
    case heron, bear

    private var model: String { self == .heron ? "Fledge" : "Cocoa" }

    public var url: URL? { resource(model) }

    public func url(for accessory: CompanionAccessory) -> URL? {
        resource(model + accessory.rawValue.capitalized)
    }

    private func resource(_ name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "usdz", subdirectory: "Companions")
    }

    public var materialNames: [String] {
        switch self {
        case .heron:
            ["Body", "Face", "Beak", "Feet", "Crest", "FinchChestnut", "CreamLid",
             "VelvetLash", "BodyNap", "FaceNap", "CrestNap"]
        case .bear:
            ["Body", "Outfit", "Face", "CocoaLid", "Lash", "FaceChestnut",
             "CocoaNap", "KnitNap", "FaceNap"]
        }
    }

    public func colorRole(at slot: Int, count: Int) -> CompanionColorRole? {
        let names = materialNames
        guard names.count == count, names.indices.contains(slot) else { return nil }
        return colorRole(names[slot])
    }

    public func colorRole(_ name: String) -> CompanionColorRole? {
        switch (self, name) {
        case (_, "Body"), (.heron, "BodyNap"), (.bear, "CocoaNap"), (.bear, "CocoaLid"): .coat
        case (.bear, "Outfit"), (.bear, "KnitNap"): .outfit
        case (.heron, "Crest"), (.heron, "CrestNap"): .crest
        default: nil
        }
    }

    public func dye(_ role: CompanionColorRole, look: AgentLook, accessory: CompanionAccessory? = nil) -> SIMD4<Float>? {
        let color: OfficeColor
        let base: Float
        switch role {
        case .coat, .crest:
            color = OfficeColor.named(look.color)
            guard color != (self == .heron ? .slate : .clay) else { return nil }
            base = role == .crest ? 0.060 : (self == .heron ? 0.345 : 0.130)
        case .outfit:
            color = OfficeColor.named(look.outfit)
            guard color != .cream else { return nil }
            base = accessory == nil ? 0.730 : 0.620
        }
        return SIMD4(color.rgb, base)
    }

    public var binding: CompanionBinding {
        self == .heron ? .fledge : .cocoa
    }
}

public struct CompanionBinding: Sendable {
    public let head, brim, jaw, eyeL, eyeR: SIMD3<Float>
    public let hat, collar, chest, lensL, lensR: SIMD3<Float>
    public let upperPitch, lowerPitch, jawLocalY: Float
    public let gazeYaw: Float = 0.135
    public let gazePitch: Float = -0.135
    public let jawPitch: Float = 0.068
    public let pivots: [String: SIMD3<Float>]

    private init(head: SIMD3<Float>, brim: SIMD3<Float>, jaw: SIMD3<Float>,
                 eyeL: SIMD3<Float>, eyeR: SIMD3<Float>, hat: SIMD3<Float>,
                 collar: SIMD3<Float>, chest: SIMD3<Float>, lensL: SIMD3<Float>, lensR: SIMD3<Float>,
                 upperPitch: Float, lowerPitch: Float, jawLocalY: Float,
                 extra: [String: SIMD3<Float>] = [:]) {
        self.head = head
        self.brim = brim
        self.jaw = jaw
        self.eyeL = eyeL
        self.eyeR = eyeR
        self.hat = hat
        self.collar = collar
        self.chest = chest
        self.lensL = lensL
        self.lensR = lensR
        self.upperPitch = upperPitch
        self.lowerPitch = lowerPitch
        self.jawLocalY = jawLocalY
        let common: [String: SIMD3<Float>] = [
            "body": .zero, "head": head, "brim": brim, "jaw": jaw,
            "eyeL": eyeL, "lidUpperL": eyeL, "lidLowerL": eyeL,
            "eyeR": eyeR, "lidUpperR": eyeR, "lidLowerR": eyeR
        ]
        pivots = common.merging(extra) { first, _ in first }
    }

    fileprivate static let fledge = CompanionBinding(
        head: [0, 0.573, 0.218], brim: [0.006, 0.866, 0.253], jaw: [0.0005, 0.667, 0.353],
        eyeL: [-0.08, 0.731, 0.3352], eyeR: [0.08, 0.731, 0.3352], hat: [0, 0.859, 0.215],
        collar: [0, 0.528, 0.3598735], chest: [0, 0.418, 0.3858252],
        lensL: [-0.08, 0.731, 0.416], lensR: [0.08, 0.731, 0.416],
        upperPitch: 0.917, lowerPitch: -0.551, jawLocalY: -0.0128,
        extra: ["browL": [-0.08, 0.814, 0.353], "browR": [0.08, 0.814, 0.353],
                "wingL": [-0.136, 0.484, 0.175], "wingR": [0.136, 0.484, 0.175],
                "legL": [-0.0632, 0.136, 0.1711], "legR": [0.0729, 0.136, 0.1602]]
    )

    fileprivate static let cocoa = CompanionBinding(
        head: [0.003, 0.59, 0.023], brim: [0.002, 0.891, 0.051], jaw: [0.02, 0.703, 0.194],
        eyeL: [-0.061, 0.811, 0.1975], eyeR: [0.0832, 0.8164, 0.1975], hat: [-0.004, 0.947, 0.066],
        collar: [0.008, 0.554, 0.143689], chest: [0.007, 0.47, 0.187753],
        lensL: [-0.061, 0.811, 0.291906], lensR: [0.0832, 0.8164, 0.294454],
        upperPitch: 0.755, lowerPitch: -0.51, jawLocalY: -0.0325,
        extra: ["armL": [-0.232, 0.478, 0.136], "armR": [0.232, 0.478, 0.136],
                "legL": [-0.121, 0.169, 0.004], "legR": [0.121, 0.169, 0.004]]
    )
}
