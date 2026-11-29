import Foundation

enum WebVideoPhase: String, Codable, Sendable {
    case advertisement, content, unknown, awaitingContent
}

enum WebVideoSelection: Equatable {
    case ready(WebVideoCandidate), advertisement, waiting, uncertain

    static func select(_ candidates: [WebVideoCandidate]) -> Self {
        let targets = candidates.filter { $0.area > 0 && !$0.src.isEmpty && $0.userInitiated && $0.interactionAt.isFinite && $0.interactionAt > 0 }
        guard let latest = targets.map(\.interactionAt).max() else { return .uncertain }
        let matches = targets.filter { $0.interactionAt == latest }
        guard matches.count == 1, let target = matches.first else { return .uncertain }
        switch target.phase {
        case .content, .unknown: return .ready(target)
        case .advertisement: return .advertisement
        case .awaitingContent: return .waiting
        }
    }
}

struct WebVideoCandidate: Codable, Equatable, Sendable {
    let documentID: String
    let elementID: String
    let src: String
    let title: String
    let currentTime: Double
    var duration: Double
    let paused: Bool
    let area: Double
    let protected: Bool
    let userInitiated: Bool
    let event: String
    var fullscreen = false
    var phase: WebVideoPhase = .unknown
    var interactionAt = 0.0
    var analysisPhase: WebVideoPhase?
    var poster: String?
    var declaredMainSource: Bool?
    var playerID: String?
    var qualities: [WebVideoQuality]?
    var canAnalyze: Bool { !src.isEmpty && [.content, .unknown].contains(analysisPhase ?? phase) }
    var analysisRestriction: String? {
        if protected { return "受保护的视频，需在网页中播放。" }
        if src.hasPrefix("blob:") { return "网页专用的视频来源，暂不支持原生播放或收藏。" }
        if nativeURL == nil { return "没有可用的 HTTPS 视频来源。" }
        return nil
    }
    var canAttemptNativePlayback: Bool { phase == .content || phase == .unknown }
    var id: String { documentID + "/" + elementID + "/" + src }
    var nativeURL: URL? {
        guard !protected, let url = URL(string: src), BrowserAddress.isBrowsableURL(url) else { return nil }
        return url
    }
    func applicableCookies(_ cookies: [HTTPCookie], pageHost: String, now: Date = .now) -> [HTTPCookie] {
        guard let url = nativeURL else { return [] }
        return Self.applicableCookies(cookies, mediaURL: url, pageHost: pageHost, now: now)
    }
    static func applicableCookies(_ cookies: [HTTPCookie], mediaURL url: URL, pageHost: String, now: Date = .now) -> [HTTPCookie] {
        guard let host = url.host?.lowercased(), host == pageHost.lowercased() else { return [] }
        let path = url.path.isEmpty ? "/" : url.path
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let bareDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let matchesDomain = host == bareDomain || (domain.hasPrefix(".") && host.hasSuffix("." + bareDomain))
            let matchesPath = path == cookie.path || (path.hasPrefix(cookie.path) &&
                (cookie.path.hasSuffix("/") || path.dropFirst(cookie.path.count).hasPrefix("/")))
            return matchesDomain && matchesPath && (cookie.expiresDate.map { $0 > now } ?? true)
        }
    }

}

enum WebVideoAction { case play, save, unsave, refresh }

struct WebVideoAnalysis: Identifiable {
    let id = UUID()
    let pageURL: URL
    var videos: [WebVideoCandidate] = []
    var isScanning = true
    var busyID: String?
    var action: WebVideoAction?
    var errors: [String: String] = [:]
    var savedIDs: Set<String> = []
    var message: String?

    static func visibleVideos(_ candidates: [WebVideoCandidate], minimumDuration: Double = 10) -> [WebVideoCandidate] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            let tooShort = minimumDuration > 0 && candidate.duration.isFinite && candidate.duration > 0 && candidate.duration < minimumDuration
            guard candidate.canAnalyze, !tooShort else { return false }
            // Only collapse a proven duplicate within the same player. Equal
            // titles or URLs in separate players are not sufficient evidence.
            let key = candidate.documentID + "/" + (candidate.playerID ?? candidate.elementID) + "/" + candidate.src
            return seen.insert(key).inserted
        }
    }
}

struct WebVideoHandoffState {
    private(set) var token: UUID?
    mutating func begin() -> UUID? {
        guard token == nil else { return nil }
        let next = UUID()
        token = next
        return next
    }
    mutating func finish(_ completed: UUID) -> Bool {
        guard token == completed else { return false }
        token = nil
        return true
    }
    mutating func reset() { token = nil }
}
