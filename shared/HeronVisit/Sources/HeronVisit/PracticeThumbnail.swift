#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import ImageIO
import SwiftUI

public extension PracticePartnerStage {
    static func portrait(for look: AgentLook) -> Image? {
        guard let partner = StudioPartner(look) else { return nil }
        if let portrait = portraits[partner] { return portrait }
        guard let url = VisitAssets.url("\(partner.rawValue)Portrait.png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let portrait = Image(decorative: image, scale: 2)
        portraits[partner] = portrait
        return portrait
    }

    private static var portraits: [StudioPartner: Image] = [:]
}
#endif
