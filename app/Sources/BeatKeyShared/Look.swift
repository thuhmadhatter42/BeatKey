import AppKit
import SwiftUI

@inline(__always) func lookRGB(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
    Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
}

public enum Plate {
    public static let backdrop = Accent(0x0a, 0x0b, 0x0d)
    public static let surface = Accent(0x12, 0x14, 0x17)
    public static let raised = Accent(0x18, 0x1a, 0x1e)
    public static let hairline = Accent(0x22, 0x25, 0x2a)
    public static let dim = Accent(0x8b, 0x8f, 0x96)
}

public struct Accent: Hashable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = min(255, max(0, r)); self.g = min(255, max(0, g)); self.b = min(255, max(0, b))
    }

    public static let amber = Accent(255, 176, 32)
    public static let lcd = Accent(12, 10, 6)
    public static let amberInk = Accent(26, 18, 6)
    public static let lightInk = Accent(246, 244, 238)

    public var rgb: (Double, Double, Double) { (r, g, b) }
    public var color: Color { lookRGB(r, g, b) }
    public var nsColor: NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }

    public var luminance: Double {
        func lin(_ c: Double) -> Double {
            let s = c / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public func contrast(with o: Accent) -> Double {
        let (a, b) = (luminance, o.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public var ink: Accent {
        let dark = self == .amber ? Accent.amberInk : Accent(r * 0.1, g * 0.1, b * 0.1)
        return contrast(with: dark) >= contrast(with: Accent.lightInk) ? dark : Accent.lightInk
    }

    public var litCap: (top: Accent, mid: Accent, bottom: Accent, legend: Accent) {
        if self == .amber {
            return (Accent(255, 228, 166), Accent(247, 179, 43), Accent(192, 127, 18), Accent(58, 42, 6))
        }
        let top = Accent(r + (255 - r) * 0.6, g + (255 - g) * 0.6, b + (255 - b) * 0.6)
        let legend = ink == Accent.lightInk ? Accent.lightInk : Accent(r * 0.23, g * 0.23, b * 0.23)
        return (top, self, Accent(r * 0.75, g * 0.75, b * 0.75), legend)
    }

    public init?(_ ns: NSColor) {
        guard let c = ns.usingColorSpace(.sRGB) else { return nil }
        self.init(Double(c.redComponent) * 255, Double(c.greenComponent) * 255, Double(c.blueComponent) * 255)
    }

    public var described: String { "rgb(\(Int(r.rounded())),\(Int(g.rounded())),\(Int(b.rounded())))" }
}

public enum CapWhite {
    public static let tint = 0.04
    private static let white = 255.0

    public static func rgb(accent: Accent, highContrast: Bool, tint t: Double = CapWhite.tint) -> (Double, Double, Double) {
        if highContrast { return (white, white, white) }
        let t = min(1, max(0, t))
        return (white + (accent.r - white) * t, white + (accent.g - white) * t, white + (accent.b - white) * t)
    }

    public static let legendTint = 0.30
    public static let legendHoverTint = 0.10

    public static func legend(accent: Accent, highContrast: Bool, hover: Bool = false) -> (Double, Double, Double) {
        rgb(accent: accent, highContrast: highContrast, tint: hover ? legendHoverTint : legendTint)
    }
}
