// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class SessionCommandTests: XCTestCase {
    func testShortCheckHasDistinctLauncherAndPulse() {
        let short = SessionCommand(["--verify-75"])
        XCTAssertEqual(short, .verify75)
        XCTAssertEqual(short?.resource, "verify-75")
        XCTAssertEqual(short?.target, 75)
        XCTAssertEqual(short?.confirmation, "75-80")
        XCTAssertEqual(short?.pulseMode, 2)
        XCTAssertNotEqual(short?.pulseMode, SessionCommand.trial(75,descent:true).pulseMode)
        XCTAssertNotEqual(short?.pulseMode, SessionCommand.trial(75,descent:false).pulseMode)
        for extra in ["50", "75", "--lower", "--trial", "--recover"] {
            XCTAssertNil(SessionCommand(["--verify-75", extra]))
        }
        XCTAssertNil(SessionCommand(["--verify-50"]))
    }
    func testOnlyCanonicalInteractiveCommands() {
        XCTAssertEqual(SessionCommand(["--check"]),.check)
        XCTAssertEqual(SessionCommand(["--recover"]),.recover)
        for verb in ["--trial","--lower"] {
            for value in -10...110 {
                let candidate=SessionCommand([verb,String(value)])
                if [50,55,60,65,70,75].contains(value) {
                    XCTAssertEqual(candidate?.target,value)
                    XCTAssertEqual(candidate?.confirmation,verb == "--lower" ? "\(value)-DOWN" : "\(value)")
                    XCTAssertEqual(candidate?.resource,(verb == "--lower" ? "lower-" : "trial-") + String(value))
                } else { XCTAssertNil(candidate) }
            }
            for text in [""," 50","50 ","+50","50.0","050","50\n","50; true","5e1","../50"] {
                XCTAssertNil(SessionCommand([verb,text]))
            }
        }
        for bad in [[],["--check","50"],["--recover","75"],["--lower"],["--trial","50","confirm"],["--root"],["--set","50"]] {
            XCTAssertNil(SessionCommand(bad))
        }
    }
    func testPreviewExpiresAndNeverChangesTargets() {
        let now=Date()
        let sample=Sample(date:now,percent:80,onAC:true,charging:false,temperatureC:34,cycles:nil,
                          millivolts:12000,milliamps:0,externalConnected:true,rawCurrent:4000,rawMax:5000,registryUpdatedAt:now,temperatureSource:nil)
        let check=SessionPreview(target:50,descent:true,input:SessionInput(time:now,uptime:20,sample:sample,
                                registration:.limit(80),full:.notObserved,normal:true,available:true,value:80))
        XCTAssertTrue(check.valid(for:.trial(50,descent:true),now:now))
        XCTAssertFalse(check.valid(for:.trial(50,descent:false),now:now))
        XCTAssertFalse(check.valid(for:.trial(55,descent:true),now:now))
        XCTAssertFalse(check.valid(for:.trial(50,descent:true),now:now.addingTimeInterval(121)))
        XCTAssertFalse(check.valid(for:.trial(50,descent:true),now:now.addingTimeInterval(-1)))
        XCTAssertFalse(check.valid(for:.recover,now:now))
    }
}
