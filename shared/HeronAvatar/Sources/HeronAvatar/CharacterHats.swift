import Foundation
import simd

/// What is on the head. A hat sits on the top of it, whatever its height.
enum CharacterHats {
    private static let half: Float = Float.pi / 2

    static func put(on h: OfficeShape, _ t: CharacterTraits, top y: Float, wide: Float) {
        let w: Float = wide / 0.3
        switch t.look.hat {
        case "cap": cap(h, t.fit, y, w)
        case "beanie": beanie(h, t.fit, y, w)
        case "party": party(h, t.fit, y, w)
        case "tophat": topHat(h, t.fit, y, w)
        case "flower": flower(h, y, w)
        case "crown": crown(h, t.fit, y, w)
        case "wizard": wizard(h, t.fit, y, w)
        case "cowboy": cowboy(h, t.fit, y, w)
        case "hardhat": hardHat(h, t.fit, y, w)
        case "chef": chef(h, y, w)
        case "graduate": graduate(h, t.fit, y, w)
        case "santa": santa(h, y, w)
        case "headphones": headphones(h, t, wide)
        default: break
        }
    }

    private static func cap(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.ball(0.27 * w, fit, 0, y - 0.15, -0.01, scale: v3(1.05, 0.8, 1.05), cap: half)
        h.box(0.34 * w, 0.03, 0.24, fit.shaded(-0.08), 0, y - 0.13, 0.33 * w, 0.014, rx: 0.12)
        h.ball(0.028, .white, 0, y + 0.065, -0.01)
    }

    private static func beanie(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.ball(0.28 * w, fit, 0, y - 0.16, -0.02, scale: v3(1.06, 0.98, 1.06), rx: -0.08, cap: half)
        h.ring(0.28 * w, 0.042, fit.shaded(0.1), 0, y - 0.15, -0.02, rx: half - 0.08)
        h.ball(0.07, .white, 0, y + 0.13, -0.04)
    }

    private static func party(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cone(0.15 * w, 0.34, fit, 0.03, y + 0.1, 0, rz: -0.1)
        h.ball(0.05, .white, 0.047, y + 0.275, 0)
        h.ring(0.115 * w, 0.017, .white, 0.022, y + 0.02, 0, rx: half, ry: 0.1)
    }

    private static func topHat(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cylinder(0.3 * w, 0.3 * w, 0.03, .ink, 0, y - 0.045, 0)
        h.cylinder(0.2 * w, 0.185 * w, 0.27, .ink, 0, y + 0.09, 0)
        h.cylinder(0.193 * w, 0.193 * w, 0.06, fit, 0, y, 0)
    }

    private static func flower(_ h: OfficeShape, _ y: Float, _ w: Float) {
        let fx: Float = 0.19 * w, fy: Float = y - 0.08, fz: Float = 0.13 * w
        for i in 0..<6 {
            let a: Float = Float(i) * 1.047
            let px: Float = fx + cos(a) * 0.062, py: Float = fy + sin(a) * 0.062
            h.ball(0.045, .white, px, py, fz + 0.02, scale: v3(1, 1, 0.6))
        }
        h.ball(0.04, .beak, fx, fy, fz + 0.045)
    }

    private static func crown(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cylinder(0.21 * w, 0.19 * w, 0.1, fit, 0, y, 0, sides: 32)
        h.ring(0.2 * w, 0.022, fit.shaded(0.06), 0, y - 0.045, 0, rx: half)
        h.cylinder(0.19 * w, 0.185 * w, 0.06, fit.shaded(-0.12), 0, y - 0.03, 0)
        let r: Float = 0.195 * w
        for i in 0..<6 {
            let a: Float = Float(i) * Float.pi / 3
            let px: Float = sin(a) * r, pz: Float = cos(a) * r
            h.cone(0.062 * w, 0.14, fit, px, y + 0.095, pz)
            h.ball(0.026, .white, px, y + 0.175, pz, sides: 14, rows: 10)
        }
    }

    private static func wizard(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cylinder(0.4 * w, 0.41 * w, 0.03, fit.shaded(-0.05), 0, y - 0.07, 0, rx: -0.05)
        h.cone(0.23 * w, 0.42, fit, 0, y + 0.13, -0.02, rx: -0.1)
        h.cone(0.1 * w, 0.22, fit, 0.02, y + 0.37, -0.09, rx: -0.6, rz: -0.2)
        h.ring(0.205 * w, 0.025, .white, 0, y - 0.025, 0, rx: half - 0.05)
        h.emblem("star", .white, 0, y + 0.12, 0.145 * w, tilt: -0.5)
    }

    private static func cowboy(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cylinder(0.42 * w, 0.4 * w, 0.03, fit, 0, y - 0.07, 0)
        h.ball(0.2 * w, fit, 0, y + 0.04, 0, scale: v3(0.92, 0.95, 1.1))
        h.ring(0.2 * w, 0.02, fit.shaded(-0.2), 0, y - 0.035, 0, rx: half)
        let edge = fit.shaded(0.03)
        for side: Float in [-1, 1] { h.pill(0.032, 0.36 * w, edge, side * 0.385 * w, y - 0.045, 0, rx: half) }
        h.ball(0.07 * w, fit.shaded(-0.08), 0, y + 0.215, 0, scale: v3(0.7, 0.4, 2))
    }

    private static func hardHat(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.ball(0.29 * w, fit, 0, y - 0.14, 0, scale: v3(1.04, 0.86, 1.06), cap: half)
        h.cylinder(0.35 * w, 0.35 * w, 0.03, fit.shaded(-0.05), 0, y - 0.135, 0.03)
        h.box(0.07, 0.05, 0.5 * w, fit.shaded(0.08), 0, y + 0.1, 0, 0.022)
    }

    private static func chef(_ h: OfficeShape, _ y: Float, _ w: Float) {
        h.cylinder(0.215 * w, 0.205 * w, 0.17, .white, 0, y + 0.01, 0)
        let r: Float = 0.14 * w
        for i in 0..<6 {
            let a: Float = Float(i) * 1.047
            h.ball(0.115 * w, .white, sin(a) * r, y + 0.15, cos(a) * r)
        }
        h.ball(0.15 * w, .white, 0, y + 0.19, 0)
    }

    private static func graduate(_ h: OfficeShape, _ fit: OfficeColor, _ y: Float, _ w: Float) {
        h.cylinder(0.215 * w, 0.23 * w, 0.13, .ink, 0, y - 0.025, 0)
        h.box(0.52 * w, 0.028, 0.52 * w, .ink, 0, y + 0.05, 0, 0.012, ry: Float.pi / 4)
        h.ball(0.022, fit, 0, y + 0.07, 0)
        h.cylinder(0.009, 0.009, 0.3 * w, fit, 0.13 * w, y + 0.069, 0.08, ry: 1, rz: half)
        h.cylinder(0.024, 0.034, 0.12, fit, 0.27 * w, y - 0.01, 0.16 * w)
    }

    private static func santa(_ h: OfficeShape, _ y: Float, _ w: Float) {
        let red = OfficeColor(0xB8343C)
        h.cone(0.27 * w, 0.36, red, 0, y + 0.09, -0.02, rx: -0.1)
        h.cone(0.13 * w, 0.28, red, 0.09, y + 0.235, -0.06, rx: -0.3, rz: -1)
        h.ring(0.255 * w, 0.055, .white, 0, y - 0.07, 0, rx: half)
        h.ball(0.065, .white, 0.23, y + 0.3, -0.09)
    }

    private static func headphones(_ h: OfficeShape, _ t: CharacterTraits, _ wide: Float) {
        let r: Float = t.robot ? 0.37 : wide + 0.035
        let y: Float = t.robot ? 0.26 : t.heron ? 0.22 : 0.25
        h.ring(r, 0.027, .ink, 0, y, 0, arc: .pi)
        for side: Float in [-1, 1] {
            h.cylinder(0.1, 0.1, 0.08, t.fit, side * r, y, 0, rz: half)
            h.cylinder(0.07, 0.07, 0.1, .ink, side * r, y, 0, rz: half)
        }
    }
}
