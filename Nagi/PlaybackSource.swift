import AVFoundation

@MainActor
struct PlaybackSource {
    let localVideo: VideoFile?
    let url: URL
    let title: String
    let asset: AVURLAsset
    let startPosition: Double?
    let timepointIdentity: String
    let pageURL: URL?
    let cookieHost: String
    let savedVideoID: UUID?
    let savedTimepointKey: String?
    let qualities: [WebVideoQuality]
    private let onlinePrivate: Bool
    var isPrivate: Bool { localVideo?.isPrivate ?? onlinePrivate }

    init(video: VideoFile, startPosition: Double? = nil) {
        localVideo = video
        url = video.url
        title = video.title
        asset = AVURLAsset(url: video.url)
        self.startPosition = startPosition
        timepointIdentity = video.timepointKey
        pageURL = nil; cookieHost = ""; savedVideoID = nil; savedTimepointKey = nil; onlinePrivate = false; qualities = []
    }

    init(webURL: URL, title: String, asset: AVURLAsset, startPosition: Double, pageURL: URL? = nil,
         cookieHost: String = "", savedVideoID: UUID? = nil, savedTimepointKey: String? = nil, isPrivate: Bool = false,
         qualities: [WebVideoQuality] = []) {
        localVideo = nil
        url = webURL
        self.title = title.isEmpty ? (webURL.host ?? "网页视频") : title
        self.asset = asset
        self.startPosition = startPosition.isFinite ? max(0, startPosition) : 0
        self.pageURL = pageURL; self.cookieHost = cookieHost; self.savedVideoID = savedVideoID
        self.savedTimepointKey = savedTimepointKey; onlinePrivate = isPrivate
        self.qualities = WebVideoQuality.available(qualities, current: webURL)
        // Keep the exact source, including signed parameters: uncertain identities
        // must not reuse another video's timestamps or thumbnails.
        timepointIdentity = "web|\((pageURL ?? webURL).absoluteString)|\(webURL.absoluteString)"
    }
}

@MainActor
struct WebPlaybackSession: Identifiable {
    let id: UUID
    let source: PlaybackSource
}
