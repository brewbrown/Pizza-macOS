// SPDX-License-Identifier: MPL-2.0
import AppKit
import XCTest
@testable import PizzaMenu

final class PizzaMenuIconTests: XCTestCase {
    @MainActor func testMenuSliceMatchesInBothStates() throws {
        let normal = PizzaMenuIcon.normal
        let alert = PizzaMenuIcon.warning
        XCTAssertTrue(normal.isTemplate)
        XCTAssertFalse(alert.isTemplate)
        XCTAssertEqual(normal.size, NSSize(width:19, height:16))
        XCTAssertEqual(alert.size, normal.size)
        for scale in [1, 2] {
            let a = try bitmap(normal, scale)
            let b = try bitmap(alert, scale)
            var solid = 0
            for y in 0..<b.pixelsHigh {
                for x in 0..<b.pixelsWide {
                    let color = try XCTUnwrap(b.colorAt(x:x,y:y)?.usingColorSpace(.sRGB))
                    let alpha = try XCTUnwrap(a.colorAt(x:x,y:y)).alphaComponent
                    XCTAssertEqual(alpha, color.alphaComponent, accuracy:0.01)
                    if color.alphaComponent > 0.9 {
                        solid += 1
                        XCTAssertEqual(color.redComponent, 1, accuracy:0.03)
                        XCTAssertEqual(color.greenComponent, 214.0/255, accuracy:0.03)
                        XCTAssertEqual(color.blueComponent, 10.0/255, accuracy:0.03)
                    }
                }
            }
            XCTAssertGreaterThan(solid, 8 * scale * scale)
            // AppKit bitmap rows count from the top. The point belongs at bottom left.
            XCTAssertGreaterThan(try XCTUnwrap(b.colorAt(x:scale, y:14*scale)).alphaComponent, 0.2)
            XCTAssertEqual(b.colorAt(x:scale, y:scale)?.alphaComponent, 0)
        }
    }

    @MainActor private func bitmap(_ image:NSImage, _ scale:Int) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:19*scale,
            pixelsHigh:16*scale, bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
            colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0))
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep:rep))
        image.draw(in:NSRect(origin:.zero,size:image.size))
        return rep
    }
}
