// SPDX-License-Identifier: MPL-2.0
import XCTest
import PizzaCore
@testable import PizzaMenu

final class LimitChangeNoticeTests: XCTestCase {
    private let start = ContinuousClock.now
    private var notice: LimitChangeNotice { .init(previous:80, target:50, start:start) }

    func testObservedRegistrationLag() {
        let agreement = LimitAgreement(manual:50, registration:.limit(80), request:.notObserved)
        XCTAssertTrue(agreement.conflict) // Still blocks control operations.
        XCTAssertEqual(notice.title, PizzaLanguage.current == .korean ? "50% 한도 적용 중" : "Applying 50% limit")
        for second in [0, 1, 33, 58, 119] {
            let applying = notice.pending(manual:50, registration:.limit(80), now:start.advanced(by:.seconds(second)))
            XCTAssertTrue(applying)
            XCTAssertFalse(LimitChangeNotice.signalWarning(trendConflict:false,agreement:agreement,applying:applying))
        }
        XCTAssertFalse(notice.pending(manual:50, registration:.limit(50), now:start.advanced(by:.seconds(59))))
        XCTAssertTrue(LimitChangeNotice.signalWarning(trendConflict:false, agreement:agreement, applying:false))
    }

    func testTimeoutDoesNotRestartOnReread() {
        for second in [120, 121, 300] {
            let applying = notice.pending(manual:50,registration:.limit(80),now:start.advanced(by:.seconds(second)))
            XCTAssertFalse(applying)
            XCTAssertTrue(LimitChangeNotice.signalWarning(trendConflict:false,agreement:.inconsistent,applying:applying))
            XCTAssertFalse(LimitChangeNotice.signalWarning(trendConflict:false,agreement:.matching,applying:applying))
        }
    }

    func testSupervisedRegistrationLagAndTimeout() {
        let change=LimitChangeNotice(previous:80,target:50,start:start,supervised:true)
        let delayed=start.advanced(by:.seconds(145))
        XCTAssertEqual(change.progress(manual:80,registration:.limit(80),now:start),PizzaLanguage.current == .korean ? "50% 요청 · 저장 확인 중  0:00" : "50% requested · Verifying limit  0:00")
        XCTAssertEqual(change.progress(manual:50,registration:.limit(80),now:start.advanced(by:.seconds(3))),PizzaLanguage.current == .korean ? "50% 저장 · macOS 등록 대기  0:03" : "50% saved · macOS registration pending  0:03")
        XCTAssertEqual(change.progress(manual:50,registration:.limit(80),now:delayed),PizzaLanguage.current == .korean ? "50% 저장 · macOS 등록 지연  2:25" : "50% saved · macOS registration delayed  2:25")
        XCTAssertTrue(change.pending(manual:50,registration:.limit(80),now:delayed,helperActive:true))
        XCTAssertFalse(change.pending(manual:50,registration:.limit(80),now:delayed))
        for registration in [PowerRegistration.ambiguous,.limit(70),.limit(50)] {
            XCTAssertFalse(change.pending(manual:50,registration:registration,now:delayed,helperActive:true))
        }
        XCTAssertFalse(change.pending(manual:50,registration:.limit(80),now:change.deadline,helperActive:true))
    }

    func testUnexpectedChangesRemainVisible() {
        XCTAssertFalse(notice.pending(manual:75,registration:.limit(80),now:start))
        XCTAssertFalse(notice.pending(manual:50,registration:.limit(65),now:start))
        XCTAssertFalse(notice.pending(manual:50,registration:.ambiguous,now:start))
        XCTAssertTrue(LimitChangeNotice.signalWarning(trendConflict:true,agreement:.matching,applying:true))
        XCTAssertTrue(LimitChangeNotice.signalWarning(trendConflict:false,agreement:.multiple,applying:true))
    }

    func testRegistrationOrderRestoreAndStandardLimits() {
        for (old, new) in [(80,50),(50,80),(80,90),(90,100),(100,85)] {
            let change = LimitChangeNotice(previous:old,target:new,start:start)
            XCTAssertTrue(change.pending(manual:old, registration:.limit(old),now:start))
            XCTAssertTrue(change.pending(manual:old, registration:.limit(new),now:start))
            XCTAssertTrue(change.pending(manual:new, registration:.unknown,now:start))
            XCTAssertTrue(change.pending(manual:new, registration:.limit(old),now:start))
            XCTAssertFalse(change.pending(manual:new, registration:.limit(new),now:start))
            XCTAssertEqual(change.pending(manual:new,registration:.none,now:start),new != 100)
        }
    }
}
