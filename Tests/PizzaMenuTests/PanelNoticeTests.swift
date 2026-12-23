// SPDX-License-Identifier: MPL-2.0
import AppKit
import PizzaCore
@testable import PizzaMenu
import XCTest

final class PanelNoticeTests: XCTestCase {
    // Conservative text budgets after the footer controls, icon and padding
    // at the 696 pt minimum dashboard width. The popover allows two lines.
    private func width(_ text: String, size: CGFloat = 12) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium)]).width
    }

    func testWarningSummariesFitAndPreserveDetails() {
        let notices = ObservationWarning.allCases.map { PanelNotice(warning: $0) }
        XCTAssertEqual(Set(notices.map(\.summary)).count, notices.count)
        for (warning, notice) in zip(ObservationWarning.allCases, notices) {
            XCTAssertEqual(notice.detail, warning.title)
            XCTAssertFalse(notice.summary.isEmpty)
            XCTAssertLessThan(width(notice.summary), 398, notice.summary)
            XCTAssertLessThan(width(notice.summary), width(notice.detail), notice.summary)
        }
        XCTAssertTrue(PanelNotice(warning: .warmPack).summary.contains("40°C"))
        XCTAssertTrue(PanelNotice(warning: .undercharge).detail.contains("10"))
    }

    func testCompactControlAndHistoryKeepDetails() {
        let control = PanelNotice.unsupportedLimit("macOS 27 · firmware")
        XCTAssertTrue(control.detail.contains("firmware"))
        XCTAssertTrue(control.summary.contains("50"))
        XCTAssertTrue(control.summary.contains("75"))
        XCTAssertLessThan(width(control.summary), 398)
        let retention = PanelNotice.retention
        for text in [retention.detail, retention.summary] {
            XCTAssertTrue(text.contains("7"))
            XCTAssertTrue(text.contains("90"))
        }
        XCTAssertLessThan(width(retention.summary), 314)
    }

    func testHistorySeparatesDiagnosticsAtMinimumWidth() {
        let notice = PanelNotice.diagnostics
        let korean = PizzaLanguage.current == .korean
        XCTAssertTrue(notice.summary.contains(korean ? "진단 로그" : "Diagnostic logs"))
        XCTAssertTrue(notice.summary.contains(korean ? "자동으로 삭제되지 않습니다" : "never expire automatically"))
        XCTAssertTrue(notice.detail.contains(korean ? "온도" : "temperature"))
        XCTAssertLessThan(width(notice.summary), 696 - 32 - 12)
    }

    func testUnconfirmedFlowKeepsMeaning() {
        let title = "Current detected · Charging unconfirmed"
        let notice = PanelNotice.flow(title, unconfirmed: true)
        XCTAssertEqual(notice.detail, title)
        XCTAssertEqual(notice.summary, PizzaLanguage.current == .korean ? "충전 미확인" : "Charging unclear")
        XCTAssertEqual(PanelNotice.flow(title, unconfirmed: false).summary, title)
    }

    func testLastFullChargeWithAndWithoutDate() {
        let missing = PanelNotice.lastFullCharge(nil)
        XCTAssertEqual(missing, PizzaLanguage.current == .korean ? "최근 완충 기록 없음" : "No full charge recorded")
        let date = Date(timeIntervalSinceReferenceDate: 12345)
        XCTAssertTrue(PanelNotice.lastFullCharge(date).contains(date.pizzaFormatted(date:.abbreviated, time:.shortened)))
    }
}
