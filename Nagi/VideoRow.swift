import AVFoundation
import SwiftUI

struct LocalVideoThumbnail: View {
    let video: VideoFile
    var iconSize: CGFloat = 22
    var badgePadding: CGFloat = 6
    @State private var thumbnail: CGImage?
    @State private var duration: Double?
    var onDuration: ((Double) -> Void)? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            NagiStyle.surfaceSecondary
            if let thumbnail {
                GeometryReader { proxy in
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            } else {
                NagiIconView(.squarePlay, size: iconSize)
                    .foregroundStyle(NagiStyle.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let duration {
                Text(NagiStyle.timestamp(duration))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(badgePadding)
            }
        }
        .accessibilityHidden(true)
        .task(id: video) {
            thumbnail = nil
            duration = nil
            let asset = AVURLAsset(url: video.url)
            if let loaded = try? await asset.load(.duration), loaded.seconds.isFinite {
                duration = loaded.seconds
                onDuration?(loaded.seconds)
            }
            guard !Task.isCancelled else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 320)
            if let image = try? await generator.image(at: .zero).image, !Task.isCancelled {
                thumbnail = image
            }
        }
    }
}

struct VideoRow: View {
    let video: VideoFile
    var progress: Double? = nil
    var displayTitle: String? = nil
    var footer: String? = nil
    @State private var duration: Double?

    var body: some View {
        HStack(spacing: 14) {
            LocalVideoThumbnail(video: video) { duration = $0 }
                .frame(width: 116, height: 74)
                .clipShape(NagiShape.card(12))

            VStack(alignment: .leading, spacing: 8) {
                Text(displayTitle ?? video.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NagiStyle.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(ByteCountFormatter.string(fromByteCount: video.size, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(NagiStyle.secondary)
                if let footer {
                    Text(footer).font(.caption).foregroundStyle(NagiStyle.secondary)
                }
                if let progress {
                    ProgressView(value: progress)
                        .tint(NagiStyle.accent)
                        .accessibilityLabel("已观看 \(Int(progress * 100))%")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 18)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayTitle ?? "播放 \(video.title)")
        .accessibilityValue(duration.map(NagiStyle.timestamp) ?? "")
    }
}
