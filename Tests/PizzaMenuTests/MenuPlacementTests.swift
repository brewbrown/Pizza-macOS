// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaMenu

final class MenuPlacementTests: XCTestCase {
    let screen = CGRect(x:0,y:65,width:1280,height:710)
    let size = CGSize(width:280,height:344)

    func testOpensBelowStatusItemAndKeepsTitleInPlaceWhenWarningsAppear() {
        let top = CGPoint(x:510,y:771)
        let normal = MenuPlacement.frame(size:size,topLeft:top,visible:screen)
        let taller = MenuPlacement.frame(size:CGSize(width:280,height:421),topLeft:top,visible:screen)
        XCTAssertEqual(normal.maxY,top.y)
        XCTAssertEqual(normal.maxY,taller.maxY)
        XCTAssertEqual(normal.minX,taller.minX)
    }

    func testRightmostItemAndBottomEdge() {
        let result = MenuPlacement.frame(size:size,topLeft:CGPoint(x:1160,y:250),visible:screen)
        XCTAssertEqual(result.maxX,screen.maxX)
        XCTAssertEqual(result.minY,screen.minY)
        XCTAssertTrue(screen.contains(result))
    }

    func testSecondaryScreenWithNegativeOrigin() {
        let second = CGRect(x:-1600,y:-130,width:1600,height:888)
        let result = MenuPlacement.frame(size:size,topLeft:CGPoint(x:-1660,y:790),visible:second)
        XCTAssertEqual(result.minX,second.minX)
        XCTAssertEqual(result.maxY,second.maxY)
        XCTAssertTrue(second.contains(result))
    }
}
