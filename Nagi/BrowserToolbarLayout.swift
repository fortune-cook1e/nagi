import Foundation

enum BrowserToolbarLayout {
    static func bottomPadding(safeArea: CGFloat) -> CGFloat { min(18, max(0, safeArea)) }
}
