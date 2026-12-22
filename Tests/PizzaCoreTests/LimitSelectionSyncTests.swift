// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class LimitSelectionSyncTests:XCTestCase {
    func testLaunchAndExternalChanges(){
        var s=LimitSelectionSync()
        XCTAssertNil(s.resolve(confirmed:nil,selected:50,paused:false))
        XCTAssertEqual(s.resolve(confirmed:80,selected:50,paused:false),80)
        XCTAssertEqual(s.resolve(confirmed:100,selected:80,paused:false),100)
        XCTAssertEqual(s.resolve(confirmed:80,selected:100,paused:false),80)
        XCTAssertNil(s.resolve(confirmed:40,selected:80,paused:false))
    }
    func testDraftAndReservation(){
        var s=LimitSelectionSync()
        s.edited()
        XCTAssertNil(s.resolve(confirmed:80,selected:50,paused:true))
        XCTAssertNil(s.resolve(confirmed:80,selected:50,paused:false))
        XCTAssertNil(s.resolve(confirmed:80,selected:50,paused:false))
        s.discard()
        XCTAssertEqual(s.resolve(confirmed:80,selected:50,paused:false),80)
        s.edited()
        XCTAssertNil(s.resolve(confirmed:50,selected:50,paused:false))
        XCTAssertEqual(s.resolve(confirmed:80,selected:50,paused:false),80)
    }
}
