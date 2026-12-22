// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore
final class MenuPolicyTests:XCTestCase {
    func testSchedule() {
        for stable in [true,false] {
            for visible in [true,false] {
                XCTAssertNil(MenuPolicy.interval(visible:visible,stable:stable,sleeping:true))
                XCTAssertEqual(MenuPolicy.interval(visible:visible,stable:stable,sleeping:false),visible ? 5:stable ? 300:30)
            }
        }
    }
    func testAlertOnceAndReconnect() {
        var a=UnpluggedAlert()
        for (n,ac,expected) in [(51,false,false),(50,false,true),(49,false,false),(51,false,false),(50,false,false),(50,true,false),(48,false,true)] {
            XCTAssertEqual(a.check(percent:n,target:50,connected:ac,enabled:true),expected)
        }
        XCTAssertFalse(a.check(percent:45,target:50,connected:false,enabled:false))
    }
}
