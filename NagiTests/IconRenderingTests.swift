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
}
