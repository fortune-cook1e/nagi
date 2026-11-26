import AVFoundation
import SwiftUI

struct VideoRow: View {
    let video: VideoFile
    var progress: Double? = nil
    var displayTitle: String? = nil
    var footer: String? = nil
    @State private var thumbnail: CGImage?
    @State private var duration: Double?

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(NagiStyle.surface)
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 116, height: 74)
                        .clipped()
                } else {
                    Image(systemName: "play.rectangle")
                        .font(.title2.weight(.light))
                        .foregroundStyle(NagiStyle.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let duration {
                    Text(NagiStyle.timestamp(duration))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }
            .frame(width: 116, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(displayTitle ?? video.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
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
        .task(id: video) {
            thumbnail = nil
            duration = nil
            let asset = AVURLAsset(url: video.url)
            if let loaded = try? await asset.load(.duration), loaded.seconds.isFinite {
                duration = loaded.seconds
            }
            guard !Task.isCancelled else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 360, height: 240)
            if let image = try? await generator.image(at: .zero).image, !Task.isCancelled {
                thumbnail = image
            }
        }
    }
}
