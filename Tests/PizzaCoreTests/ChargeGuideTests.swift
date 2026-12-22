// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class ChargeGuideTests:XCTestCase {
    func testEachStopHasItsOwnShortHint() throws {
        let guides = try LimitPlan.choices.map { try XCTUnwrap(ChargeGuide.entry($0)) }
        XCTAssertEqual(guides.count,11)
        XCTAssertEqual(Set(guides.map(\.note)).count,guides.count)
        for guide in guides {
            XCTAssertFalse(guide.title.isEmpty)
            XCTAssertTrue((1...46).contains(guide.note.count))
        }
        for unsupported in [0,40,45,51,99,101] { XCTAssertNil(ChargeGuide.entry(unsupported)) }
    }
    func testStorageFindingsRemainSeparateFromUsageAdvice() {
        for high in [50,55,60] { XCTAssertEqual(ChargeGuide.entry(high)?.source,.keil) }
        XCTAssertEqual(ChargeGuide.entry(70)?.source,.majherova)
        XCTAssertEqual(ChargeGuide.entry(80)?.source,.apple)
        for high in [65,85,90,95] { XCTAssertEqual(ChargeGuide.entry(high)?.source,.usage) }
    }
}
