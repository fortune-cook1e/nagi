import SwiftUI
import UIKit

enum NagiIcon: CaseIterable {
    case bookmark
    case check
    case chevronLeft
    case chevronRight
    case circleAlert
    case circleArrowDown
    case circleMinus
    case circleX
    case clock
    case cloud
    case ellipsis
    case fastForward
    case film
    case folder
    case globe
    case history
    case house
    case image
    case info
    case keyRound
    case layers
    case list
    case listTree
    case lock
    case lockKeyholeOpen
    case maximize
    case menu
    case minimize
    case pause
    case pencil
    case pictureInPicture
    case pin
    case pinOff
    case play
    case plus
    case refresh
    case rewind
    case scan
    case scanFace
    case search
    case settings
    case shieldCheck
    case slidersHorizontal
    case squarePlay
    case star
    case sun
    case starFill
    case bookmarkFill
    case triangleAlert
    case trash
    case undo
    case video
    case videoOff
    case volume
    case wifiOff
    case close

    // Native controls may extract the UIImage and ignore SwiftUI sizing modifiers.
    var tabBarImage: UIImage { nativeImage(size: 24) }

    func nativeImage(size: CGFloat) -> UIImage {
        let target = CGSize(width: size, height: size)
        return UIGraphicsImageRenderer(size: target).image { _ in
            guard let source = UIImage(named: assetName) else { return }
            let scale = min(target.width / source.size.width, target.height / source.size.height)
            let fitted = CGSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: CGRect(
                x: (target.width - fitted.width) / 2,
                y: (target.height - fitted.height) / 2,
                width: fitted.width,
                height: fitted.height
            ))
        }.withRenderingMode(.alwaysTemplate)
    }

    var assetName: String {
        switch self {
        case .bookmark: "phosphor-bookmark"
        case .check: "phosphor-check"
        case .chevronLeft: "phosphor-caret-left"
        case .chevronRight: "phosphor-caret-right"
        case .circleAlert: "phosphor-warning-circle"
        case .circleArrowDown: "phosphor-arrow-circle-down"
        case .circleMinus: "phosphor-minus-circle"
        case .circleX: "phosphor-x-circle"
        case .clock: "phosphor-clock"
        case .cloud: "phosphor-cloud"
        case .ellipsis: "phosphor-dots-three"
        case .fastForward: "phosphor-fast-forward"
        case .film: "phosphor-film-slate"
        case .folder: "phosphor-folder"
        case .globe: "phosphor-globe"
        case .history: "phosphor-clock-counter-clockwise"
        case .house: "phosphor-house"
        case .image: "phosphor-image"
        case .info: "phosphor-info"
        case .keyRound: "phosphor-key"
        case .layers: "phosphor-stack"
        case .list: "phosphor-list"
        case .listTree: "phosphor-tree-structure"
        case .lock: "phosphor-lock"
        case .lockKeyholeOpen: "phosphor-lock-open"
        case .maximize: "phosphor-corners-out"
        case .menu: "phosphor-list"
        case .minimize: "phosphor-corners-in"
        case .pause: "phosphor-pause"
        case .pencil: "phosphor-pencil"
        case .pictureInPicture: "phosphor-picture-in-picture"
        case .pin: "phosphor-push-pin"
        case .pinOff: "phosphor-push-pin-slash"
        case .play: "phosphor-play"
        case .plus: "phosphor-plus"
        case .refresh: "phosphor-arrow-clockwise"
        case .rewind: "phosphor-rewind"
        case .scan: "phosphor-scan"
        case .scanFace: "phosphor-scan-smiley"
        case .search: "phosphor-magnifying-glass"
        case .settings: "phosphor-gear-six"
        case .shieldCheck: "phosphor-shield-check"
        case .slidersHorizontal: "phosphor-sliders-horizontal"
        case .squarePlay: "phosphor-monitor-play"
        case .star: "phosphor-star"
        case .sun: "phosphor-sun"
        case .starFill: "phosphor-star-fill"
        case .bookmarkFill: "phosphor-bookmark-fill"
        case .triangleAlert: "phosphor-warning"
        case .trash: "phosphor-trash"
        case .undo: "phosphor-arrow-u-up-left"
        case .video: "phosphor-video-camera"
        case .videoOff: "phosphor-video-camera-slash"
        case .volume: "phosphor-speaker-high"
        case .wifiOff: "phosphor-wifi-slash"
        case .close: "phosphor-x"
        }
    }
}

struct NagiIconView: View {
    private let icon: NagiIcon
    private let width: CGFloat
    private let height: CGFloat

    init(_ icon: NagiIcon, size: CGFloat = 18) {
        self.icon = icon
        width = size
        height = size
    }

    init(_ icon: NagiIcon, width: CGFloat, height: CGFloat) {
        self.icon = icon
        self.width = width
        self.height = height
    }

    var body: some View {
        Image(icon.assetName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: width, height: height)
    }
}

struct NagiIconLabel: View {
    let title: String
    let icon: NagiIcon
    var size: CGFloat = 18

    var nativeImage: UIImage { icon.nativeImage(size: size) }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: nativeImage)
                .renderingMode(.template)
        }
    }
}
