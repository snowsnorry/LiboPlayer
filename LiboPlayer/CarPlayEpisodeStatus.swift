import UIKit

@MainActor
struct CarPlayEpisodeStatus: Equatable {
    let finished: Bool
    let progress: CGFloat
    private let time: String?

    init(episode: Episode, player: PodcastPlayer) {
        finished = player.isFinished(episode)
        let duration = player.current?.id == episode.id && player.duration > 0 ? player.duration : episode.duration
        guard duration.isFinite, duration > 0 else {
            progress = 0
            time = nil
            return
        }
        // History includes persisted seeks and is checkpointed during playback. Using it
        // avoids reloading a focused CarPlay list on every player clock tick.
        let savedPosition = player.history.resume(episode)
        let position = finished || savedPosition >= duration ? 0 : savedPosition
        progress = CGFloat(position / duration)
        guard let minutes = Int(exactly: max(1, ceil((duration - position) / 60))) else {
            time = nil
            return
        }
        if position > 0 {
            time = AppLocalization.string("\(minutes)m left")
        } else {
            time = Duration.seconds(Double(minutes) * 60).formatted(.units(allowed: [.minutes], width: .abbreviated).locale(AppLocalization.locale))
        }
    }

    func subtitle() -> String? {
        guard finished else { return time }
        return time.map { "✓ " + $0 } ?? "✓"
    }

    // Template rows have no text-opacity setting. Tone down the artwork while keeping
    // played items selectable. Shelf elements also need a progress track on older systems.
    func cover(_ image: UIImage, showProgress: Bool = false) -> UIImage {
        guard finished || (showProgress && progress > 0) else { return image }
        let size = image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            let source = image.isSymbolImage ? image.withTintColor(.lightGray, renderingMode: .alwaysOriginal) : image
            source.draw(in: bounds, blendMode: .normal, alpha: finished ? 0.75 : 1)
            if showProgress && progress > 0 {
                let track = CGRect(x: size.width * 0.08, y: size.height * 0.86, width: size.width * 0.84, height: size.height * 0.065)
                let pill = UIBezierPath(roundedRect: track, cornerRadius: track.height / 2)
                UIColor.black.withAlphaComponent(0.7).setFill()
                pill.fill()
                pill.addClip()
                UIColor.systemPurple.setFill()
                UIRectFill(CGRect(x: track.minX, y: track.minY, width: track.width * progress, height: track.height))
            }
        }
    }
}
