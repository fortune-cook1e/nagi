import XCTest
import UIKit
@testable import Nagi

final class IconRenderingTests: XCTestCase {
    @MainActor
    func testSystemTabIconsHaveBoundedIntrinsicSizeAndTemplateTinting() throws {
        for icon in [NagiIcon.squarePlay, .globe] {
            XCTAssertNotNil(UIImage(named: icon.assetName, in: Bundle(for: LibraryModel.self), compatibleWith: nil))
            let image = icon.tabBarImage
            XCTAssertEqual(image.size, CGSize(width: 24, height: 24))
            XCTAssertEqual(image.renderingMode, .alwaysTemplate)
            XCTAssertNotNil(image.cgImage)
        }
    }
    @MainActor
    func testNativeActionLabelsUseSmallSquareTemplateImages() {
        for icon in [NagiIcon.trash, .lock, .lockKeyholeOpen, .globe, .refresh, .undo, .chevronLeft, .list, .listTree] {
            for size: CGFloat in [16, 18, 22] {
                let label = NagiIconLabel(title: "Action", icon: icon, size: size)
                XCTAssertEqual(label.nativeImage.size, CGSize(width: size, height: size))
                XCTAssertEqual(label.nativeImage.renderingMode, .alwaysTemplate)
                XCTAssertNotNil(label.nativeImage.cgImage)
            }
        }
    }

}
