// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

/// All commands go to a temporary fixture. Nothing here contacts PowerUI.
final class LowLimitTests: XCTestCase, @unchecked Sendable {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("Pizza low limit \(UUID())", isDirectory: true)
    private var journal: URL { root.appendingPathComponent("receipt.json") }
    private var hasReceipt: Bool { FileManager.default.fileExists(atPath: journal.path) }
    private var driver: NativeDriver {
        NativeDriver(testExecutable: root.appendingPathComponent("fixture"), timeout: 5)
    }

    private func put(_ text: String, _ name: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func writes() throws -> [String] {
        try String(contentsOf: root.appendingPathComponent("writes"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try put("80", "level")
        try put("true", "trial")
        try put("", "writes")
        try put(#"""
        #!/bin/sh
        set -eu
        cd "$(/usr/bin/dirname "$0")"
        current=$(/bin/cat level)
        case "$1" in
          read)
            [ "$#" -eq 1 ] || exit 64
            enabled=$(/bin/cat trial)
            range=$enabled
            if [ -f legacy ]; then range=false; fi
            printf '{"manual":%s,"levels":[80,85,90,95,100],"trial60":%s,"trialRange":%s}\n' "$current" "$enabled" "$range"
            ;;
          set|trial-descent)
            printf '%s\n' "$*" >> writes
            [ "$#" -eq 3 ] || exit 64
            [ "$current" = "$2" ] || exit 5
            [ -f receipt.json ] || exit 65
            if [ -f failure ]; then exit "$(/bin/cat failure)"; fi
            if [ -f deferred ]; then exit 0; fi
            case "$1 $2 $3" in
              "set 85 80"|"set 80 85") ;;
              "set 80 "*|"trial-descent 80 "*)
                case "$3" in 50|55|60|65|70|75) ;; *) exit 66 ;; esac
                ;;
              "set "*" 80")
                case "$2" in 40|45|50|55|60|65|70|75) ;; *) exit 66 ;; esac
                ;;
              *) exit 66 ;;
            esac
            printf '%s' "$3" > level
            ;;
          *) exit 64 ;;
        esac
        """#, "fixture")
        try FileManager.default.setAttributes([.posixPermissions: 0o700],
            ofItemAtPath: root.appendingPathComponent("fixture").path)
    }

    override func tearDownWithError() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private func connected() async throws -> (LimitController, LimitReading) {
        let c = LimitController(driver: driver, storeURL: journal, retries: 1, pause: .zero,
                                validate: { _ in })
        let catalog = try await c.discover()
        let result = try await c.connect(catalog)
        return (c, result)
    }

    private func expect(_ expected: LimitError, _ operation: () async throws -> LimitReading,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("Unexpected success", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? LimitError, expected, file: file, line: line)
        }
    }

    func testTrialIsExplicitAndSeparateFromAdvertisedLimits() async throws {
        let catalog = try driver.discover()
        XCTAssertTrue(catalog.canRequestTrial)
        XCTAssertEqual(catalog.available, [80,85,90,95,100])
        let (c, first) = try await connected()
        XCTAssertEqual(first.systemLimit, 80)
        for n in [40,45,50,55,60,65,70,75] {
            await expect(.unsupported) { try await c.apply(n) }
        }
        for retired in [40,45] {
            await expect(.unsupported) { try await c.requestTrial(retired) }
            await expect(.unsupported) { try await c.requestTrial(retired,allowDescent:true) }
        }
        XCTAssertTrue(try writes().isEmpty)
        let active = try await c.requestSixty()
        XCTAssertEqual(active.outcome, .applied)
        XCTAssertEqual(active.systemLimit, 60)
        XCTAssertEqual(active.restoreLimit, 80)
        XCTAssertNil(active.topUpExpiresAt)
        XCTAssertTrue(hasReceipt)
        await expect(.conflict) { try await c.requestSixty() }
        await expect(.conflict) { try await c.apply(80) }
        await expect(.conflict) { try await c.startTopUp(expiresAt: Date().addingTimeInterval(7200)) }
        await expect(.conflict) { try await c.apply(85) }
        XCTAssertEqual(try writes(), ["set 80 60"])
        let restored = try await c.restore()
        XCTAssertEqual(restored.outcome, .restored)
        XCTAssertEqual(restored.systemLimit, 80)
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["set 80 60", "set 60 80"])
    }

    func testVersion06LowLimitsRemainReadableAndRestorableOnly() async throws {
        for retired in [40,45] {
            try put(String(retired), "level")
            let (external, unowned) = try await connected()
            XCTAssertEqual(unowned.systemLimit, retired)
            XCTAssertNil(unowned.restoreLimit)
            await expect(.conflict) { try await external.apply(80) }
            await expect(.conflict) { try await external.restore() }
            await expect(.conflict) { try await external.requestSixty() }
            await expect(.conflict) { try await external.startTopUp(expiresAt: Date().addingTimeInterval(7200)) }
            try put(#"""
            {"catalog":{"entries":{},"nativeLevels":[80,85,90,95,100],"allowsTrial":true,"trialRange":true},
             "original":80,"before":80,"target":\#(retired),"created":0,"confirmed":true}
            """#, "receipt.json")
            let (c, state) = try await connected()
            XCTAssertEqual(state.systemLimit, retired)
            XCTAssertEqual(state.restoreLimit, 80)
            XCTAssertFalse(state.mayRestoreAutomatically)
            await expect(.stale) { try await c.restore(automatically:true) }
            await expect(.conflict) { try await c.apply(80) }
            let restored = try await c.restore()
            XCTAssertEqual(restored.outcome, .restored)
            XCTAssertEqual(restored.systemLimit, 80)
            XCTAssertFalse(hasReceipt)
        }
        XCTAssertEqual(try writes(), ["set 40 80", "set 45 80"])
    }

    func testNoTrialFlagOrWrongBaselineNeverLaunchesSetter() async throws {
        try put("false", "trial")
        let (disabled, _) = try await connected()
        await expect(.lowPreflight) { try await disabled.requestSixty() }
        try put("60", "level")
        XCTAssertThrowsError(try driver.discover())
        try put("true", "trial")
        for n in [85,90,95,100] {
            try put(String(n), "level")
            let (c, _) = try await connected()
            await expect(.lowPreflight) { try await c.requestSixty() }
        }
        XCTAssertTrue(try writes().isEmpty)
        XCTAssertFalse(hasReceipt)
    }

    func testUnownedSixtyCannotBeClaimedOrReplaced() async throws {
        try put("60", "level")
        let (c, result) = try await connected()
        XCTAssertEqual(result.systemLimit, 60)
        XCTAssertNil(result.restoreLimit)
        await expect(.conflict) { try await c.restore() }
        await expect(.conflict) { try await c.apply(80) }
        await expect(.conflict) { try await c.requestSixty() }
        await expect(.conflict) { try await c.startTopUp(expiresAt: Date().addingTimeInterval(7200)) }
        XCTAssertTrue(try writes().isEmpty)
        XCTAssertFalse(hasReceipt)
    }

    func testExplicitRejectionAndPreflightRefusalRemoveReceipt() async throws {
        let (c, _) = try await connected()
        for (code, error) in [("8", LimitError.lowRejected), ("9", LimitError.lowPreflight)] {
            try put(code, "failure")
            await expect(error) { try await c.requestSixty() }
            XCTAssertFalse(hasReceipt)
            let readBack = try await c.refresh()
            XCTAssertEqual(readBack.systemLimit, 80)
            XCTAssertNil(readBack.restoreLimit)
        }
        XCTAssertEqual(try writes(), ["set 80 60", "set 80 60"])
    }

    func testRejectedDescentDoesNotRetryOrFallBackAfterRestart() async throws {
        let (c, _) = try await connected()
        try put("8", "failure")
        await expect(.lowRejected) { try await c.requestTrial(60,allowDescent:true) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("failure"))
        _ = try await c.refresh()
        let (restarted, state) = try await connected()
        XCTAssertEqual(state.systemLimit, 80)
        XCTAssertNil(state.restoreLimit)
        await expect(.noRecovery) { try await restarted.restore(automatically:true) }
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["trial-descent 80 60"])
    }

    func testAmbiguousFailureKeepsReceiptAndForbidsReplay() async throws {
        try put("6", "failure")
        let (c, _) = try await connected()
        await expect(.denied) { try await c.requestSixty() }
        XCTAssertTrue(hasReceipt)
        let (resumed, pending) = try await connected()
        XCTAssertEqual(pending.outcome, .pending)
        await expect(.pending) { try await resumed.requestSixty() }
        await expect(.pending) { try await resumed.restore() }
        XCTAssertEqual(try writes(), ["set 80 60"])
        XCTAssertTrue(hasReceipt)
    }

    func testDelayedReadbackDoesNotRepeatRequestAcrossRestart() async throws {
        try put("", "deferred")
        let (c, _) = try await connected()
        let initial = try await c.requestSixty()
        XCTAssertEqual(initial.outcome, .pending)
        XCTAssertNil(initial.restoreLimit)
        try FileManager.default.removeItem(at: root.appendingPathComponent("deferred"))
        try put("60", "level")
        let (resumed, result) = try await connected()
        XCTAssertEqual(result.outcome, .applied)
        XCTAssertEqual(result.restoreLimit, 80)
        XCTAssertEqual(try writes(), ["set 80 60"])
        let restored = try await resumed.restore()
        XCTAssertEqual(restored.outcome, .restored)
        XCTAssertEqual(try writes(), ["set 80 60", "set 60 80"])
    }

    func testExternalChangeTakesPriorityOverSixtyRestoration() async throws {
        let (c, _) = try await connected()
        _ = try await c.requestSixty()
        try put("95", "level")
        let result = try await c.restore()
        XCTAssertEqual(result.outcome, .outsideChange)
        XCTAssertEqual(result.systemLimit, 95)
        XCTAssertNil(result.restoreLimit)
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["set 80 60"])
    }

    func testExternalReturnToEightyEndsTrialWithoutReassertingSixty() async throws {
        let (c, _) = try await connected()
        _ = try await c.requestSixty()
        try put("80", "level")
        let changed = try await c.restore(automatically:true)
        XCTAssertEqual(changed.outcome, .outsideChange)
        XCTAssertEqual(changed.systemLimit, 80)
        XCTAssertNil(changed.restoreLimit)
        XCTAssertFalse(changed.mayRestoreAutomatically)
        _ = try await c.refresh()
        let (_, state) = try await connected()
        XCTAssertEqual(state.outcome, .read)
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["set 80 60"])
    }

    func testExistingRecoveryValueCannotBeReplacedByTrial() async throws {
        try put("85", "level")
        let (c, _) = try await connected()
        _ = try await c.apply(80)
        let existing = try Data(contentsOf: journal)
        await expect(.lowPreflight) { try await c.requestSixty() }
        XCTAssertEqual(try Data(contentsOf: journal), existing)
        let restored = try await c.restore()
        XCTAssertEqual(restored.systemLimit, 85)
        XCTAssertEqual(try writes(), ["set 85 80", "set 80 85"])
    }

    func testNativeReceiptWithoutExperimentalFieldsRemainsRecoverable() async throws {
        try put("85", "level")
        try put(#"""
        {"catalog":{"entries":{},"nativeLevels":[80,85,90,95,100]},
         "original":80,"before":80,"target":85,"created":0,"confirmed":true}
        """#, "receipt.json")
        let (c, state) = try await connected()
        XCTAssertEqual(state.restoreLimit, 80)
        XCTAssertEqual(state.outcome, .applied)
        XCTAssertTrue(try writes().isEmpty)
        let restored = try await c.restore()
        XCTAssertEqual(restored.systemLimit, 80)
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["set 85 80"])
    }

    func testRangeRequiresExplicitRequestAndDescentIsNotSticky() async throws {
        let (c, _) = try await connected()
        let low = try await c.requestTrial(65,allowDescent:true)
        XCTAssertEqual(low.systemLimit,65)
        XCTAssertEqual(low.restoreLimit,80)
        XCTAssertTrue(low.mayRestoreAutomatically)
        await expect(.conflict) { try await c.requestTrial(50,allowDescent:true) }
        await expect(.conflict) { try await c.apply(80) }
        await expect(.conflict) { try await c.startTopUp(expiresAt:Date().addingTimeInterval(60)) }
        let automatic = try await c.restore(automatically:true)
        XCTAssertEqual(automatic.outcome,.restored)
        let ordinary = try await c.requestTrial(50)
        XCTAssertEqual(ordinary.systemLimit,50)
        let (newController, recovered) = try await connected()
        XCTAssertFalse(recovered.mayRestoreAutomatically)
        await expect(.stale) { try await newController.restore(automatically:true) }
        let restored = try await newController.restore()
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertFalse(hasReceipt)
        XCTAssertEqual(try writes(), ["trial-descent 80 65","set 65 80","set 80 50","set 50 80"])
    }

    func testDescentFailureClassesAndUncertainResponseAreNotReplayed() async throws {
        let (c, _) = try await connected()
        for (code,error) in [("8",LimitError.lowRejected),("9",LimitError.lowPreflight),("5",LimitError.stale)] {
            try put(code,"failure")
            await expect(error) { try await c.requestTrial(75,allowDescent:true) }
            XCTAssertFalse(hasReceipt)
        }
        try put("6","failure")
        await expect(.denied) { try await c.requestTrial(75,allowDescent:true) }
        XCTAssertTrue(hasReceipt)
        let (resumed, state) = try await connected()
        XCTAssertEqual(state.outcome,.pending)
        await expect(.pending) { try await resumed.requestTrial(55) }
        XCTAssertEqual(try writes(),Array(repeating:"trial-descent 80 75",count:4))
    }

    func testOutsideLowTargetCannotBeClaimedOrRestored() async throws {
        let (c, _) = try await connected()
        _ = try await c.requestTrial(55)
        try put("45","level")
        let observed = try await c.restore(automatically:true)
        XCTAssertEqual(observed.outcome,.outsideChange)
        XCTAssertNil(observed.restoreLimit)
        XCTAssertFalse(hasReceipt)
        await expect(.conflict) { try await c.restore() }
        XCTAssertEqual(try writes(),["set 80 55"])
    }

    func testLegacyHelperCanOnlyRequestSixtyWithoutDescent() async throws {
        try put("","legacy")
        let (c, _) = try await connected()
        await expect(.lowPreflight) { try await c.requestTrial(55) }
        await expect(.lowPreflight) { try await c.requestTrial(60,allowDescent:true) }
        _ = try await c.requestSixty()
        try FileManager.default.removeItem(at:root.appendingPathComponent("legacy"))
        let (updated, recovery) = try await connected()
        XCTAssertEqual(recovery.restoreLimit,80)
        _ = try await updated.restore()
        XCTAssertEqual(try writes(),["set 80 60","set 60 80"])
    }

    func testRejectsForgedTrialTransitionBetweenTwoLowLevels() async throws {
        try put("55","level")
        try put(#"""
        {"catalog":{"entries":{},"nativeLevels":[80,85,90,95,100],"allowsTrial":true,"trialRange":true},
         "original":80,"before":65,"target":55,"created":0,"confirmed":true}
        """#, "receipt.json")
        do { _ = try await connected(); XCTFail("Unexpected receipt") }
        catch { XCTAssertEqual(error as? LimitError,.saveFailed) }
        XCTAssertTrue(hasReceipt)
        XCTAssertTrue(try writes().isEmpty)
    }
}
