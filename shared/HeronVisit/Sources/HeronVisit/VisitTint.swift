import Foundation
#if canImport(UIKit)
import UIKit
public typealias VisitTint = UIColor
#elseif canImport(AppKit)
import AppKit
public typealias VisitTint = NSColor
#endif

public enum VisitPaint {
    public static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> VisitTint {
        #if canImport(UIKit)
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
        #else
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        #endif
    }

    public static func white(_ white: CGFloat, _ alpha: CGFloat = 1) -> VisitTint {
        #if canImport(UIKit)
        UIColor(white: white, alpha: alpha)
        #else
        NSColor(white: white, alpha: alpha)
        #endif
    }
}
