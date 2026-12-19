import Foundation
import SwiftUI
import UIKit
import CoreImage

/// Dominant colour palette extracted from album artwork.
struct Palette: Equatable {
    let top: Color
    let bottom: Color
    let accent: Color

    static let fallback = Palette(
        top: Color(red: 0.18, green: 0.20, blue: 0.34),
        bottom: Color(red: 0.07, green: 0.08, blue: 0.15),
        accent: Color(red: 0.42, green: 0.52, blue: 0.96)
    )
}

private final class PaletteBox {
    let value: Palette
    init(_ value: Palette) { self.value = value }
}

/// Extracts a clean, readable gradient palette from an album image using CoreImage.
enum PaletteExtractor {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let context = CIContext(options: [.workingColorSpace: colorSpace])

    static func palette(from image: UIImage) -> Palette {
        guard let ciImage = CIImage(image: image),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: ciImage,
                kCIInputExtentKey: CIVector(cgRect: ciImage.extent)
              ]),
              let output = filter.outputImage else {
            return .fallback
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: colorSpace
        )

        let r = CGFloat(bitmap[0]) / 255.0
        let g = CGFloat(bitmap[1]) / 255.0
        let b = CGFloat(bitmap[2]) / 255.0

        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)

        if saturation < 0.06 {
            // Near-neutral artwork gets a calm indigo accent instead of muddy grey-red.
            hue = 0.63
        }

        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let topSaturation = min(max(saturation * 1.15, 0.24), 0.86)
        let topBrightness = min(max(0.20 + luminance * 0.55, 0.24), 0.58)
        let bottomBrightness = max(topBrightness * 0.48, 0.07)
        let accentBrightness = min(topBrightness * 1.65 + 0.12, 0.95)
        let accentSaturation = min(max(saturation * 1.4, 0.48), 0.95)

        return Palette(
            top: Color(UIColor(hue: hue, saturation: topSaturation, brightness: topBrightness, alpha: 1)),
            bottom: Color(UIColor(hue: hue, saturation: min(topSaturation * 1.1, 0.9), brightness: bottomBrightness, alpha: 1)),
            accent: Color(UIColor(hue: hue, saturation: accentSaturation, brightness: accentBrightness, alpha: 1))
        )
    }
}

/// Loads and caches artwork images and their extracted palettes.
final class ArtworkLoader {
    static let shared = ArtworkLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let paletteCache = NSCache<NSString, PaletteBox>()

    private init() {
        cache.countLimit = 150
        paletteCache.countLimit = 80
    }

    func image(for urlString: String?) async -> UIImage? {
        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let key = urlString as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let loaded: UIImage?
        if url.isFileURL {
            loaded = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)
            }.value
        } else {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (data, _) = try await URLSession.shared.data(for: request)
                loaded = await Task.detached(priority: .utility) {
                    UIImage(data: data)
                }.value
            } catch {
                loaded = nil
            }
        }

        if let loaded {
            cache.setObject(loaded, forKey: key)
        }
        return loaded
    }

    func palette(for urlString: String?) async -> Palette? {
        guard let urlString, !urlString.isEmpty else { return nil }
        let key = urlString as NSString
        if let cached = paletteCache.object(forKey: key) { return cached.value }
        guard let image = await image(for: urlString) else { return nil }
        let extracted = PaletteExtractor.palette(from: image)
        paletteCache.setObject(PaletteBox(extracted), forKey: key)
        return extracted
    }

    func clearCache() {
        cache.removeAllObjects()
        paletteCache.removeAllObjects()
    }
}

/// Async album artwork thumbnail with rounded corners and a music-note placeholder.
struct ArtworkImage: View {
    let urlString: String?
    let size: CGFloat
    var cornerRadius: CGFloat = 12
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: max(14, size * 0.3), weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: urlString) {
            image = nil
            image = await ArtworkLoader.shared.image(for: urlString)
        }
    }
}
