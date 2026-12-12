import SwiftUI
import UIKit

struct CoverTint: Codable, Equatable {
    private let hue: Double

    var weeklyBackground: Color {
        Color(hue: hue, saturation: 0.72, brightness: 0.31)
    }

    func premiereBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.50, brightness: 0.25)
            : Color(hue: hue, saturation: 0.105, brightness: 0.995)
    }

    // Sample the same image that Cover displays. Weight saturated pixels so that
    // white margins and black typography don't wash out the artwork's accent.
    @MainActor static func sample(_ image: Image) -> Self? {
        let side = 16
        let thumbnail = ImageRenderer(content: image.resizable().frame(width: 16, height: 16))
        guard let source = thumbnail.cgImage else { return nil }
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        var hues = [CGFloat](repeating: 0, count: 24)
        for offset in stride(from: 0, to: side * side * 4, by: 4) {
            let color = UIColor(red: CGFloat(pixels[offset]) / 255,
                                green: CGFloat(pixels[offset + 1]) / 255,
                                blue: CGFloat(pixels[offset + 2]) / 255, alpha: 1)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            let bin = Int((hue * CGFloat(hues.count)).rounded()) % hues.count
            hues[bin] += saturation * saturation * brightness
        }
        guard let peak = hues.enumerated().max(by: { $0.element < $1.element }), peak.element > 1 else { return nil }
        return Self(hue: Double(peak.offset) / Double(hues.count))
    }
}
