import SwiftUI

/// What the seasons, the weather and the visitors look like: `Lake/lake.json`.
struct LakePictures: Decodable, Sendable {
    /// One shape of a picture: a filled path, or a line when it has a width.
    struct Shape: Decodable, Sendable {
        let color: LakeRGB
        let path: Path
        let width: Double?
        /// A lit window or lantern, which the hour does not dim.
        let glows: Bool

        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            let color = try list.decode(String.self), outline = try list.decode(String.self)
            self.color = LakeRGB(color)
            path = LakeOutline.path(outline)
            width = list.isAtEnd ? nil : try list.decode(Double.self)
            glows = color == "#FFE9C4"
        }
    }

    /// The colours a season gives the far hills, the near hills and the reeds, and whether snow lies on the hills.
    struct Land: Decodable, Sendable {
        let far, near, reed: LakeRGB
        let snowy: Bool

        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            far = LakeRGB(try list.decode(String.self))
            near = LakeRGB(try list.decode(String.self))
            reed = LakeRGB(try list.decode(String.self))
            snowy = try list.decode(Int.self) > 0
        }
    }

    struct Air: Decodable, Sendable {
        let clouds: Int
        let grey, fog, rainbow: Double
    }

    /// Rain, snow, petals or leaves. Sizes and speeds are for a scene 220 high.
    struct Falls: Decodable, Sendable {
        let colours: [String]
        let count: Int
        let width, height, speed, sway: Double
    }

    let land: [String: Land]
    let light: [String: Double]
    let dull: [String: String]
    let air: [String: Air]
    let bow: [String]
    let falls: [String: Falls]
    let island: [String: [Shape]]
    let grown: [String: [Shape]]
    let visitors: [String: [Shape]]

    /// nil only if the file in this app is damaged, which a test rules out. The lake is then drawn without them.
    static let all: LakePictures? = try? JSONDecoder().decode(LakePictures.self, from: Data(LakeFile.pictures.utf8))
}

/// Reads the paths of `lake.json`: M, L, Q, C and Z as in SVG, and `O cx cy rx ry` for an oval.
enum LakeOutline {
    static func path(_ text: String) -> Path {
        var path = Path(), command: Character = " ", numbers: [Double] = [], word = ""

        func point(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }

        func endWord() {
            guard !word.isEmpty else { return }
            numbers.append(Double(word) ?? 0)
            word = ""
            switch (command, numbers.count) {
            case ("M", 2): path.move(to: point(0))
            case ("L", 2): path.addLine(to: point(0))
            case ("Q", 4): path.addQuadCurve(to: point(2), control: point(0))
            case ("C", 6): path.addCurve(to: point(4), control1: point(0), control2: point(2))
            case ("O", 4): path.addEllipse(in: CGRect(x: numbers[0] - numbers[2], y: numbers[1] - numbers[3], width: numbers[2] * 2, height: numbers[3] * 2))
            default: return
            }
            numbers = []
        }

        for c in text {
            if c.isLetter {
                endWord()
                command = c
                numbers = []
                if c == "Z" { path.closeSubpath() }
            } else if c == " " || c == "," {
                endWord()
            } else {
                word.append(c)
            }
        }
        endWord()
        return path
    }
}
