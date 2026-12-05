import UIKit

/// CarPlay takes display-ready images. Share downloads between shelves and episode lists.
@MainActor
final class CarPlayArtwork {
    private static let coverSize = CGSize(width: 384, height: 384)
    let placeholder: UIImage
    private let images = NSCache<NSURL, UIImage>()
    private var waiting: [URL: Task<UIImage?, Never>] = [:]
    private var retryAfter: [URL: Date] = [:]

    init() {
        let size = Self.coverSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        placeholder = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.22, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let config = UIImage.SymbolConfiguration(pointSize: size.height * 0.40, weight: .medium)
            if let glyph = UIImage(systemName: "waveform", withConfiguration: config) {
                glyph.withTintColor(.lightGray, renderingMode: .alwaysOriginal)
                    .draw(at: CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2))
            }
        }
        images.totalCostLimit = 24 * 1024 * 1024
    }

    static func episodeCard(_ image: UIImage, title: String, status: CarPlayEpisodeStatus) -> UIImage {
        let size = CGSize(width: 300, height: 240)
        let bounds = CGRect(origin: .zero, size: size)
        let artwork = CGRect(x: 79, y: 6, width: 142, height: 142)
        let footer = CGRect(x: 0, y: artwork.maxY + 6, width: size.width, height: size.height - artwork.maxY - 6)
        let inset: CGFloat = 12
        let textWidth = size.width - 2 * inset
        let titleFont = UIFont.systemFont(ofSize: 17.5, weight: .semibold)
        let titleArea = CGRect(x: inset, y: footer.minY + 4, width: textWidth, height: ceil(titleFont.lineHeight * 2))
        let detailArea = CGRect(x: inset, y: titleArea.maxY + 2, width: textWidth, height: 20)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.12, alpha: 1).setFill()
            context.fill(bounds)
            let scale = min(artwork.width / max(image.size.width, 1), artwork.height / max(image.size.height, 1))
            let width = image.size.width * scale
            let height = image.size.height * scale
            context.cgContext.saveGState()
            UIBezierPath(roundedRect: artwork, cornerRadius: 5).addClip()
            let source = image.isSymbolImage ? image.withTintColor(.lightGray, renderingMode: .alwaysOriginal) : image
            source.draw(in: CGRect(x: artwork.midX - width / 2, y: artwork.midY - height / 2, width: width, height: height),
                        blendMode: .normal, alpha: status.finished ? 0.65 : 1)
            context.cgContext.restoreGState()

            UIColor(white: 0.16, alpha: 1).setFill()
            context.fill(footer)
            let textColor = UIColor(white: status.finished ? 0.72 : 1, alpha: 1)
            (title as NSString).draw(with: titleArea, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
                                     attributes: [.font: titleFont, .foregroundColor: textColor], context: nil)
            if let subtitle = status.subtitle() {
                (subtitle as NSString).draw(in: detailArea, withAttributes: [.font: UIFont.systemFont(ofSize: 15),
                                                                            .foregroundColor: UIColor(white: 0.8, alpha: 1)])
            }
            if status.progress > 0 {
                let track = CGRect(x: inset, y: detailArea.maxY + 3, width: textWidth, height: 4)
                let path = UIBezierPath(roundedRect: track, cornerRadius: 2)
                UIColor(white: 0.32, alpha: 1).setFill()
                path.fill()
                path.addClip()
                UIColor.systemPurple.setFill()
                context.fill(CGRect(x: track.minX, y: track.minY, width: track.width * status.progress, height: track.height))
            }
        }
    }

    func cached(_ address: String?) -> UIImage? {
        guard let address, let url = URL(string: address) else { return nil }
        return images.object(forKey: url as NSURL)
    }

    func load(_ address: String?, apply: @escaping (UIImage) -> Void) {
        guard let address else { return }
        if let image = cached(address) { apply(image); return }
        Task { if let image = await image(at: address) { apply(image) } }
    }

    func image(at address: String?) async -> UIImage? {
        guard let address, let url = URL(string: address), url.scheme == "https" else { return nil }
        if let image = images.object(forKey: url as NSURL) { return image }
        if let pending = waiting[url] { return await pending.value }
        if let date = retryAfter[url], Date() < date { return nil }
        let pending = Task<UIImage?, Never> {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let original = UIImage(data: data) else { return nil }
                return await original.byPreparingThumbnail(ofSize: Self.coverSize)
            } catch { return nil }
        }
        waiting[url] = pending
        let image = await pending.value
        waiting.removeValue(forKey: url)
        if let image {
            images.setObject(image, forKey: url as NSURL, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
            retryAfter.removeValue(forKey: url)
        } else {
            retryAfter[url] = Date().addingTimeInterval(30)
        }
        return image
    }
}
