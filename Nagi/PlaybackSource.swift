import AVFoundation

@MainActor
struct PlaybackSource {
    let localVideo: VideoFile?
    let url: URL
    let title: String
    let asset: AVURLAsset
    let startPosition: Double?
    var isPrivate: Bool { localVideo?.isPrivate ?? false }

    init(video: VideoFile) {
        localVideo = video
        url = video.url
        title = video.title
        asset = AVURLAsset(url: video.url)
        startPosition = nil
    }

    init(webURL: URL, title: String, asset: AVURLAsset, startPosition: Double) {
        localVideo = nil
        url = webURL
        self.title = title.isEmpty ? (webURL.host ?? "网页视频") : title
        self.asset = asset
        self.startPosition = startPosition.isFinite ? max(0, startPosition) : 0
    }
}

@MainActor
struct WebPlaybackSession: Identifiable {
    let id: UUID
    let source: PlaybackSource
}
