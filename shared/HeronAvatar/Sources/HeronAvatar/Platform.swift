import simd
#if canImport(AppKit)
import AppKit
public typealias PlatformColor = NSColor
typealias PlatformView = NSView

func platformSRGB(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> PlatformColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
#else
import UIKit
public typealias PlatformColor = UIColor
typealias PlatformView = UIView

func platformSRGB(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> PlatformColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
#endif

/// A point with one exact type, so the compiler never has to guess it in the middle of a sum.
func v3(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3<Float>(x, y, z) }
