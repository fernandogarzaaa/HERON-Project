import Foundation
import simd

public enum CompanionColorRole: Sendable, Equatable {
    case coat, outfit, crest, skin
}

public enum CompanionAccessory: String, Sendable, CaseIterable {
    case cowboy, monocle, bowtie, scarf, tie

    public var joint: String {
        switch self {
        case .cowboy: "brim"
        case .monocle: "head"
        case .bowtie, .scarf, .tie: "body"
        }
    }

    public var onHead: Bool { joint != "body" }

    public static func selected(by look: AgentLook) -> [Self] {
        allCases.filter {
            switch $0 {
            case .cowboy: look.hat == $0.rawValue
            case .monocle: look.glasses == $0.rawValue
            case .bowtie, .scarf, .tie: look.wear == $0.rawValue
            }
        }
    }

    public var materialNames: [String] {
        switch self {
        case .cowboy: ["Outfit", "ChestnutLeather", "LeatherPiping", "HoneyThread", "SuedeGold", "OutfitNap"]
        case .monocle: ["SuedeGold"]
        case .bowtie, .scarf: ["Outfit", "OutfitNap"]
        case .tie: ["Silk"]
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
        // The silk of a made-to-measure tie takes the outfit's color only on who has no other clothes to show it: `dye` decides.
        name == "Outfit" || name == "OutfitNap" || name == "Silk" ? .outfit : nil
    }
}

public enum CompanionBody: String, Sendable, CaseIterable {
    case heron, bear, fox, frog, robot, owl, dragon, cat, dog, rabbit, person

    /// The sculpted character a saved look asks for. nil shows the classic figure.
    public init?(look: AgentLook) {
        self.init(rawValue: look.body)
    }

    private var model: String { self == .heron ? "Fledge" : traits?.model ?? "Cocoa" }

    /// Glasses that are part of the sculpture. They are taken off when the saved look doesn't ask for them.
    public var sculptedGlasses: String? {
        switch self {
        case .owl: "round"
        case .dragon: "monocle"
        default: nil
        }
    }

    public func wearsSculptedGlasses(_ look: AgentLook) -> Bool { sculptedGlasses != nil && sculptedGlasses == look.glasses }

    /// The material to leave out for this look.
    public func hiddenMaterial(_ look: AgentLook) -> String? {
        sculptedGlasses == nil || wearsSculptedGlasses(look) ? nil : "BurnishedBrass"
    }

    public var url: URL? { Self.resource(model) }

    /// The hair this character wears for a look, as a file of its own. Tall hair lies flat under a closed hat.
    public func hair(_ look: AgentLook) -> String? {
        guard self == .person else { return nil }
        let style = AgentLook.hairs.contains(look.hair) ? look.hair : "short"
        return Self.closedHats.contains(look.hat) && ["curly", "bun", "spiky"].contains(style) ? "short" : style
    }

    public func hairURL(_ look: AgentLook) -> URL? { hair(look).flatMap { Self.resource(model + $0.capitalized) } }

    public static let closedHats: Set = ["cap", "beanie", "tophat", "wizard", "cowboy", "hardhat", "chef", "graduate", "santa"]

    public func url(for accessory: CompanionAccessory) -> URL? {
        if sculptedGlasses == accessory.rawValue { return nil }
        if ownsArt(accessory) { return Self.resource(model + accessory.rawValue.capitalized) }
        if accessory == .tie { return Self.resource("FoxTie") }
        return traits == nil ? nil : Self.resource("Cocoa" + accessory.rawValue.capitalized)
    }

    /// Whether the piece was made for this character. Otherwise it borrows Cocoa's, or the fox's tie, moved by `placement`.
    public func ownsArt(_ accessory: CompanionAccessory) -> Bool {
        switch self {
        case .heron, .bear: accessory != .tie
        case .fox, .cat, .frog: accessory == .tie
        case .owl, .dragon: accessory == .bowtie
        default: false
        }
    }

    /// Where a piece goes, in the space of the character's own model.
    public func placement(_ accessory: CompanionAccessory) -> simd_float4x4 {
        guard traits != nil || accessory == .tie, !ownsArt(accessory) else { return matrix_identity_float4x4 }
        let from = CompanionBinding.cocoa, size = CompanionFit.cocoa
        func moved(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ scale: SIMD3<Float>) -> simd_float4x4 {
            var move = simd_float4x4(diagonal: SIMD4(scale, 1))
            move.columns.3 = SIMD4(b - a * scale, 1)
            return move
        }
        let neck = fit.collarRadii / size.collarRadii
        switch accessory {
        case .cowboy:
            let head = fit.hatRadii / size.hatRadii
            return moved(from.hat, binding.hat, [head.x, (head.x + head.y) / 2, head.y])
        case .monocle:
            return moved(size.lensL, fit.lensL, SIMD3(repeating: fit.lensRadius / size.lensRadius))
        case .tie:
            let fox = CompanionTraits.fox
            let size = min(1.35, max(0.8, fit.collarRadii.x / fox.fit.collarRadii.x))
            // Leans the tie so it lies along this chest.
            func slope(_ body: CompanionBinding) -> Float { (body.chest.z - body.collar.z) / (body.chest.y - body.collar.y) }
            let lean = slope(binding) - slope(fox.binding)
            var lie = matrix_identity_float4x4
            lie.columns.1.z = lean
            lie.columns.3.z = (self == .robot ? 0.040 : 0.008) - lean * binding.collar.y
            return lie * moved(fox.binding.collar, binding.collar, SIMD3(repeating: size))
        case .bowtie:
            return moved(from.collar, binding.collar, SIMD3(repeating: min(1, max(0.62, neck.x))))
        case .scarf:
            return moved(from.collar, binding.collar, [neck.x, (neck.x + neck.y) / 2, neck.y])
        }
    }

    static func resource(_ name: String) -> URL? {
        files.url(forResource: name, withExtension: "usdz", subdirectory: "Companions")
    }

    private static let files = home(of: .main) { .module }

    /// The packed Mac app has the sculptures in its own Contents/Resources (packaging/macos/build-app.sh). `Bundle.module` stops
    /// the program there, because that app has no package bundles, so it is asked only where the app has no such folder.
    static func home(of app: Bundle, or package: () -> Bundle) -> Bundle {
        app.url(forResource: "Companions", withExtension: nil) == nil ? package() : app
    }

    public var materialNames: [String] {
        switch self {
        case .heron:
            ["Body", "Face", "Beak", "Feet", "Crest", "FinchChestnut", "CreamLid",
             "VelvetLash", "BodyNap", "FaceNap", "CrestNap"]
        case .bear:
            ["Body", "Outfit", "Face", "CocoaLid", "Lash", "FaceChestnut",
             "CocoaNap", "KnitNap", "FaceNap"]
        default: traits?.materials ?? []
        }
    }

    public func colorRole(at slot: Int, count: Int) -> CompanionColorRole? {
        let names = materialNames
        guard names.count == count, names.indices.contains(slot) else { return nil }
        return colorRole(names[slot])
    }

    public func colorRole(_ name: String) -> CompanionColorRole? {
        if traits != nil {
            return name.hasPrefix("Coat") ? .coat : name.hasPrefix("Outfit") ? .outfit : name.hasPrefix("Skin") ? .skin : nil
        }
        return switch (self, name) {
        case (_, "Body"), (.heron, "BodyNap"), (.bear, "CocoaNap"), (.bear, "CocoaLid"): .coat
        case (.bear, "Outfit"), (.bear, "KnitNap"): .outfit
        case (.heron, "Crest"), (.heron, "CrestNap"): .crest
        default: nil
        }
    }

    public func dye(_ role: CompanionColorRole, look: AgentLook, accessory: CompanionAccessory? = nil) -> SIMD4<Float>? {
        let color: OfficeColor
        let base: Float
        if let traits, accessory == nil {
            if role == .skin {
                guard look.skin != "s4" else { return nil }
                color = .skin(look.skin)
            } else {
                color = OfficeColor.named(role == .coat ? look.color : look.outfit)
            }
            guard let light = traits.base[role], color != traits.natural[role] else { return nil }
            return SIMD4(color.rgb, light)
        }
        switch role {
        case .skin: return nil
        case .coat, .crest:
            color = OfficeColor.named(look.color)
            guard color != (self == .heron ? .slate : .clay) else { return nil }
            base = role == .crest ? 0.060 : (self == .heron ? 0.345 : 0.130)
        case .outfit:
            color = OfficeColor.named(look.outfit)
            if let accessory, accessory == .tie || traits != nil && ownsArt(accessory) {
                return self == .heron ? SIMD4(color.rgb, 0.256) : nil
            }
            guard color != .cream else { return nil }
            base = accessory == nil ? 0.730 : 0.620
        }
        return SIMD4(color.rgb, base)
    }

    public var binding: CompanionBinding {
        self == .heron ? .fledge : traits?.binding ?? .cocoa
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

    init(head: SIMD3<Float>, brim: SIMD3<Float>, jaw: SIMD3<Float>,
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

    static let fledge = CompanionBinding(
        head: [0, 0.573, 0.218], brim: [0.006, 0.866, 0.253], jaw: [0.0005, 0.667, 0.353],
        eyeL: [-0.08, 0.731, 0.3352], eyeR: [0.08, 0.731, 0.3352], hat: [0, 0.859, 0.215],
        collar: [0, 0.528, 0.3598735], chest: [0, 0.418, 0.3858252],
        lensL: [-0.08, 0.731, 0.416], lensR: [0.08, 0.731, 0.416],
        upperPitch: 0.917, lowerPitch: -0.551, jawLocalY: -0.0128,
        extra: ["browL": [-0.08, 0.814, 0.353], "browR": [0.08, 0.814, 0.353],
                "wingL": [-0.136, 0.484, 0.175], "wingR": [0.136, 0.484, 0.175],
                "legL": [-0.0632, 0.136, 0.1711], "legR": [0.0729, 0.136, 0.1602]]
    )

    static let cocoa = CompanionBinding(
        head: [0.003, 0.59, 0.023], brim: [0.002, 0.891, 0.051], jaw: [0.02, 0.703, 0.194],
        eyeL: [-0.061, 0.811, 0.1975], eyeR: [0.0832, 0.8164, 0.1975], hat: [-0.004, 0.947, 0.066],
        collar: [0.008, 0.554, 0.143689], chest: [0.007, 0.47, 0.187753],
        lensL: [-0.061, 0.811, 0.291906], lensR: [0.0832, 0.8164, 0.294454],
        upperPitch: 0.755, lowerPitch: -0.51, jawLocalY: -0.0325,
        extra: ["armL": [-0.232, 0.478, 0.136], "armR": [0.232, 0.478, 0.136],
                "legL": [-0.121, 0.169, 0.004], "legR": [0.121, 0.169, 0.004]]
    )
}
