import AppKit
import XCTest
@testable import HerdyApp

final class BrandAssetsTests: XCTestCase {
    func testAppIconAssetLoads() {
        let icon = HerdyBrandAssets.appIconImage
        XCTAssertNotNil(icon)
        XCTAssertGreaterThan(icon?.size.width ?? 0, 0)
        XCTAssertGreaterThan(icon?.size.height ?? 0, 0)
    }

    func testMenuBarTemplateAssetsLoad() {
        for isActive in [true, false] {
            let icon = HerdyBrandAssets.menuBarImage(isActive: isActive)
            XCTAssertNotNil(icon, "Expected menu bar icon for isActive=\(isActive)")
            XCTAssertEqual(icon?.isTemplate, true)
            XCTAssertEqual(icon?.size, NSSize(width: 18, height: 18))
        }
    }
}
