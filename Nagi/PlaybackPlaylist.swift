import Foundation

enum PlaybackPlaylist {
    static func videos(for current: VideoFile, ordinary: [VideoFile], privateVideos: [VideoFile], privateAccessAllowed: Bool) -> [VideoFile] {
        if current.isPrivate {
            return privateAccessAllowed ? privateVideos.filter(\.isPrivate) : []
        }
        return ordinary.filter { !$0.isPrivate }
    }
}
