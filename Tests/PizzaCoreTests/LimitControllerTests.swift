// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

private final class TestDriver: LimitDriver, @unchecked Sendable {
    // Access is sequential in each isolated test. Concurrent test uses Gate.
    var list = (["Get","80","85","90","95","100"]).map { "Pizza Limit \($0) (\(UUID()))" }
    var level = 80
    var writes = [Int]()
    var instant = true
    var failure: LimitError?
    func discover() throws -> ShortcutCatalog { try ShortcutCatalog(list:list.joined(separator:"\n")) }
    func read(_ catalog: ShortcutCatalog) throws -> Int { level }
    func write(_ next: Int, expecting: Int, using catalog: ShortcutCatalog) throws {
        writes.append(next)
        if let failure { throw failure }
        if instant { level = next }
    }
}

private actor Gate {
    var waiting = false
    var allow = false
    var checks = 0
    func pause(on check: Int = 1) async {
        checks += 1
        guard checks == check else { return }
        waiting = true
        while !allow { await Task.yield() }
    }
    func rejectSecondCheck() throws {
        checks += 1
        if checks == 2 { throw LimitError.conflict }
    }
    func resume() { allow = true }
}

final class LimitControllerTests: XCTestCase, @unchecked Sendable {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("PizzaTests-\(UUID())/transaction.json")
    private let backend = TestDriver()
    override func tearDown() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        super.tearDown()
    }
    private func ready(_ validation: @escaping @Sendable (Bool) async throws -> Void = { _ in }) async throws -> LimitController {
        let c = LimitController(driver:backend, storeURL:file, retries:2, pause:.zero, validate:validation)
        let catalog = try await c.discover()
        _ = try await c.connect(catalog)
        return c
    }
    func testShortcutRenamePreservesRecoveryOnlyForSameIdentifiers() throws {
        let current = try backend.discover()
        let original = backend.list.joined(separator: "\n").replacingOccurrences(of: "Pizza Limit ", with: Legacy036.shortcutPrefix)
        XCTAssertThrowsError(try ShortcutCatalog(list: original)) {
            XCTAssertEqual($0 as? LimitError, .missing("Pizza Limit Get"))
        }
        let encoded = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
            .replacingOccurrences(of: "Pizza Limit ", with: Legacy036.shortcutPrefix)
        let saved = try JSONDecoder().decode(ShortcutCatalog.self, from: Data(encoded.utf8))
        XCTAssertEqual(saved.available, current.available)
        XCTAssertEqual(saved.shortcutPrefix, "Pizza Limit ")
        XCTAssertEqual(current.shortcutPrefix, "Pizza Limit ")
        XCTAssertNoThrow(try current.validateRecovery(from: saved, original: 80, target: 85))
        backend.list[2] = "Pizza Limit 85 (\(UUID()))"
        XCTAssertThrowsError(try backend.discover().validateRecovery(from: saved, original: 80, target: 85)) {
            XCTAssertEqual($0 as? LimitError, .changed)
        }
    }
    func testNeverMixShortcutNames() {
        let mixed = "Pizza Limit Get (\(UUID()))\n\(Legacy036.shortcutPrefix)80 (\(UUID()))"
        XCTAssertThrowsError(try ShortcutCatalog(list: mixed)) {
            XCTAssertEqual($0 as? LimitError, .ambiguous)
        }
    }
    func testRoundTrip() async throws {
        let c = try await ready()
        let set = try await c.apply(85)
        XCTAssertEqual(set.outcome,.applied)
        XCTAssertEqual(set.systemLimit,85)
        XCTAssertEqual(set.restoreLimit,80)
        let restored = try await c.restore()
        XCTAssertEqual(restored.outcome,.restored)
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertEqual(backend.writes,[85,80])
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
    func testChainedTargetsRestoreFirstValue() async throws {
        let c = try await ready()
        for n in [85,90,95,100] {
            let r = try await c.apply(n)
            XCTAssertEqual(r.restoreLimit,80)
        }
        _ = try await c.restore()
        XCTAssertEqual(backend.writes,[85,90,95,100,80])
    }

    func testTopUpAndAutomaticReturn() async throws {
        let c = try await ready()
        let expiry = Date().addingTimeInterval(7200)
        let full = try await c.startTopUp(expiresAt:expiry)
        XCTAssertEqual(full.systemLimit,100)
        XCTAssertEqual(full.topUpExpiresAt,expiry)
        XCTAssertEqual(full.topUpReturnLimit,80)
        XCTAssertEqual(full.restoreLimit,80)
        XCTAssertTrue(full.mayEndTopUpAutomatically)
        let ended = try await c.endTopUp(automatically:true)
        XCTAssertEqual(ended.outcome,.restored)
        XCTAssertEqual(ended.systemLimit,80)
        XCTAssertNil(ended.topUpExpiresAt)
        XCTAssertNil(ended.topUpReturnLimit)
        XCTAssertFalse(ended.mayEndTopUpAutomatically)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        do { _ = try await c.endTopUp(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.noRecovery) }
        XCTAssertEqual(backend.writes,[100,80])
    }

    func testTopUpPreservesBothPriorLimits() async throws {
        let c = try await ready()
        _ = try await c.apply(85)
        let full = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        XCTAssertEqual(full.topUpReturnLimit,85)
        XCTAssertEqual(full.restoreLimit,80)
        let ended = try await c.endTopUp()
        XCTAssertEqual(ended.outcome,.applied)
        XCTAssertEqual(ended.systemLimit,85)
        XCTAssertEqual(ended.restoreLimit,80)
        XCTAssertNil(ended.topUpExpiresAt)
        let restored = try await c.restore()
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertEqual(backend.writes,[85,100,85,80])
    }

    func testFullRestoreDuringTemporaryChargeReturnsDirectlyToOriginal() async throws {
        let c = try await ready()
        _ = try await c.apply(95)
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        let restored = try await c.restore()
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertNil(restored.topUpExpiresAt)
        XCTAssertEqual(backend.writes,[95,100,80])
    }

    func testTopUpWithOriginal100DoesNotForgetIntermediateLimit() async throws {
        backend.level = 100
        let c = try await ready()
        let unchanged = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        XCTAssertEqual(unchanged.outcome,.unchanged)
        XCTAssertNil(unchanged.topUpExpiresAt)
        _ = try await c.apply(80)
        let full = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        XCTAssertEqual(full.outcome,.applied)
        XCTAssertEqual(full.topUpReturnLimit,80)
        XCTAssertEqual(full.restoreLimit,100)
        let ended = try await c.endTopUp(automatically:true)
        XCTAssertEqual(ended.systemLimit,80)
        XCTAssertEqual(ended.restoreLimit,100)
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        let restored = try await c.restore()
        XCTAssertEqual(restored.outcome,.restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        XCTAssertEqual(backend.writes,[80,100,80,100])
    }

    func testNoRecurringTopUpOrSilentDeadlineExtension() async throws {
        let c = try await ready()
        for invalid in [Date.distantPast, Date(timeIntervalSinceReferenceDate:.infinity)] {
            do { _ = try await c.startTopUp(expiresAt:invalid); XCTFail() }
            catch { XCTAssertEqual(error as? TopUpError,.expired) }
        }
        let expiry = Date().addingTimeInterval(7200)
        _ = try await c.startTopUp(expiresAt:expiry)
        do { _ = try await c.apply(90); XCTFail() }
        catch { XCTAssertEqual(error as? TopUpError,.active) }
        do { _ = try await c.startTopUp(expiresAt:expiry.addingTimeInterval(60)); XCTFail() }
        catch { XCTAssertEqual(error as? TopUpError,.active) }
        let refreshed = try await c.refresh()
        XCTAssertEqual(refreshed.topUpExpiresAt,expiry)
        XCTAssertEqual(backend.writes,[100])
    }

    func testRestartOnlyAllowsManualRecoveryOfTemporaryLimit() async throws {
        let c = try await ready()
        _ = try await c.apply(90)
        let expiry = Date().addingTimeInterval(7200)
        _ = try await c.startTopUp(expiresAt:expiry)
        let next = try await ready()
        let loaded = try await next.refresh()
        XCTAssertEqual(loaded.topUpExpiresAt,expiry)
        XCTAssertEqual(loaded.topUpReturnLimit,90)
        XCTAssertFalse(loaded.mayEndTopUpAutomatically)
        do { _ = try await next.endTopUp(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? TopUpError,.manualRecovery) }
        XCTAssertEqual(backend.writes,[90,100])
        _ = try await next.endTopUp()
        _ = try await next.restore()
        XCTAssertEqual(backend.writes,[90,100,90,80])
    }

    func testExternalChangeWinsOverAutomaticTopUpCompletion() async throws {
        let c = try await ready()
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        backend.level = 95
        let ended = try await c.endTopUp(automatically:true)
        XCTAssertEqual(ended.outcome,.outsideChange)
        XCTAssertNil(ended.topUpExpiresAt)
        XCTAssertNil(ended.restoreLimit)
        XCTAssertEqual(backend.level,95)
        XCTAssertEqual(backend.writes,[100])
    }

    func testPendingTopUpDoesNotReplayEitherWrite() async throws {
        let c = try await ready()
        backend.instant = false
        let expiry = Date().addingTimeInterval(7200)
        let pending = try await c.startTopUp(expiresAt:expiry)
        XCTAssertEqual(pending.outcome,.pending)
        XCTAssertEqual(pending.topUpExpiresAt,expiry)
        XCTAssertFalse(pending.mayEndTopUpAutomatically)
        do { _ = try await c.endTopUp(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.pending) }
        backend.level = 100
        let accepted = try await c.refresh()
        XCTAssertTrue(accepted.mayEndTopUpAutomatically)
        let ending = try await c.endTopUp(automatically:true)
        XCTAssertEqual(ending.outcome,.pending)
        XCTAssertNil(ending.topUpExpiresAt)
        do { _ = try await c.endTopUp(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.pending) }
        backend.level = 80
        let restored = try await c.refresh()
        XCTAssertEqual(restored.outcome,.restored)
        XCTAssertEqual(backend.writes,[100,80])
    }

    func testChangedIntermediateShortcutPreventsRecoveryOnRestart() async throws {
        let c = try await ready()
        _ = try await c.apply(85)
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        backend.list[2] = "Pizza Limit 85 (\(UUID()))"
        do { _ = try await ready(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.changed) }
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        XCTAssertEqual(backend.writes,[85,100])
    }

    func testTopUpEndPermitsRecoveryOnBatteryPower() async throws {
        let c = try await ready()
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        let next = try await ready { restoring in
            if !restoring { throw LimitError.unavailable }
        }
        _ = try await next.endTopUp()
        XCTAssertEqual(backend.writes,[100,80])
    }

    func testTopUpWithdrawalAfterNativePreflightFailure() async throws {
        let c = try await ready()
        _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        backend.failure = .stale
        do { _ = try await c.endTopUp(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.stale) }
        let unchanged = try await c.refresh()
        XCTAssertTrue(unchanged.mayEndTopUpAutomatically)
        XCTAssertEqual(unchanged.topUpReturnLimit,80)
    }
    func testNoOpAndLowTarget() async throws {
        let c = try await ready()
        let r = try await c.apply(80)
        XCTAssertEqual(r.outcome,.unchanged)
        for n in [0,60,79,81,105] {
            do { _ = try await c.apply(n); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.unsupported) }
        }
        XCTAssertTrue(backend.writes.isEmpty)
    }
    func testLostResponseNoReplay() async throws {
        let c = try await ready()
        backend.instant = false
        let pending = try await c.apply(85)
        XCTAssertEqual(pending.outcome,.pending)
        do { _ = try await c.apply(85); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.pending) }
        backend.level = 85
        let actual = try await c.refresh()
        XCTAssertEqual(actual.outcome,.applied)
        XCTAssertEqual(backend.writes,[85])
    }
    func testRestartAndConditionalRestore() async throws {
        let c = try await ready()
        _ = try await c.apply(90)
        let afterCrash = try await ready()
        XCTAssertEqual(backend.writes,[90])
        let restored = try await afterCrash.restore()
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertEqual(backend.writes,[90,80])
    }
    func testOutsideChangeWins() async throws {
        let c = try await ready()
        _ = try await c.apply(85)
        backend.level = 95
        let result = try await c.restore()
        XCTAssertEqual(result.outcome,.outsideChange)
        XCTAssertEqual(backend.writes,[85])
        XCTAssertNil(result.restoreLimit)
    }
    func testMissingRollbackShortcut() async throws {
        backend.list.remove(at:1)
        let c = try await ready()
        do { _ = try await c.apply(85); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.missing("Pizza Limit 80")) }
        XCTAssertTrue(backend.writes.isEmpty)
    }
    func testAmbiguousAndReplacedShortcuts() async throws {
        let c = try await ready()
        backend.list[1] = "Pizza Limit 80 (\(UUID()))"
        do { _ = try await c.apply(85); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.changed) }
        backend.list.append(backend.list[0])
        XCTAssertThrowsError(try backend.discover())
        XCTAssertTrue(backend.writes.isEmpty)
    }
    func testConflictPreventsRequest() async throws {
        let c = try await ready { _ in throw LimitError.conflict }
        do { _ = try await c.apply(85); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.conflict) }
        XCTAssertTrue(backend.writes.isEmpty)
    }
    func testFailedWriteNotReportedAsApplied() async throws {
        backend.failure = .denied
        let c = try await ready()
        do { _ = try await c.apply(85); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.denied) }
        let state = try await c.refresh()
        XCTAssertEqual(state.outcome,.pending)
        try await c.release()
        XCTAssertEqual(backend.writes,[85])
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
    func testOverlappingRequestsRejected() async throws {
        let gate = Gate()
        let c = try await ready { _ in await gate.pause() }
        let first = Task { try await c.apply(85) }
        while !(await gate.waiting) { await Task.yield() }
        do { _ = try await c.apply(95); XCTFail() } catch { XCTAssertEqual(error as? LimitError,.occupied) }
        await gate.resume()
        _ = try await first.value
        XCTAssertEqual(backend.writes,[85])
    }
    func testInterveningChangeQuarantinesDelayedWriteAcrossRestart() async throws {
        let c = try await ready()
        backend.instant = false
        _ = try await c.apply(85)
        backend.level = 95
        let changed = try await c.refresh()
        XCTAssertEqual(changed.outcome, .uncertain)
        XCTAssertNil(changed.restoreLimit)
        backend.level = 85
        let resumed = try await ready()
        let late = try await resumed.refresh()
        XCTAssertEqual(late.outcome, .uncertain)
        do { _ = try await resumed.restore(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .pending) }
        do { _ = try await resumed.apply(90); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .pending) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try await resumed.release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(backend.writes, [85])
    }

    func testExpiredLegacyRequestCannotClaimLateMatch() async throws {
        let c = try await ready()
        backend.instant = false
        _ = try await c.apply(85)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:file)) as? [String:Any])
        legacy.removeValue(forKey:"requestID")
        legacy.removeValue(forKey:"uncertain")
        legacy["created"] = Date().timeIntervalSinceReferenceDate - 181
        try JSONSerialization.data(withJSONObject:legacy).write(to:file, options:.atomic)
        backend.level = 85
        let resumed = try await ready()
        let late = try await resumed.refresh()
        XCTAssertEqual(late.outcome, .uncertain)
        XCTAssertNil(late.restoreLimit)
        backend.level = 80
        let again = try await resumed.refresh()
        XCTAssertEqual(again.outcome, .uncertain)
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        XCTAssertEqual(backend.writes, [85])
    }

    func testTimedOutTopUpCannotClaimMatchingExternalLimit() async throws {
        let c = try await ready()
        _ = try await c.apply(85)
        backend.failure = .timedOut
        do { _ = try await c.startTopUp(expiresAt:Date().addingTimeInterval(7200)); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .timedOut) }
        backend.failure = nil
        let pending = try await c.refresh()
        XCTAssertEqual(pending.outcome, .pending)

        // Another controller sets the requested value within the confirmation window.
        backend.level = 100
        let matching = try await c.refresh()
        XCTAssertEqual(matching.restoreLimit, 80)
        XCTAssertEqual(matching.topUpReturnLimit, 85)
        XCTAssertFalse(matching.mayRestoreAutomatically)
        XCTAssertFalse(matching.mayEndTopUpAutomatically)
        do { _ = try await c.restore(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .stale) }
        do { _ = try await c.endTopUp(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? TopUpError, .manualRecovery) }
        XCTAssertEqual(backend.writes, [85,100])

        let manual = try await c.restore()
        XCTAssertEqual(manual.outcome, .restored)
        XCTAssertEqual(backend.writes, [85,100,80])
    }

    func testTimedOutRestoreIsNotRetriedAfterRestart() async throws {
        let c = try await ready()
        _ = try await c.apply(90)
        backend.failure = .timedOut
        do { _ = try await c.restore(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .timedOut) }
        backend.failure = nil
        let resumed = try await ready()
        do { _ = try await resumed.restore(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .pending) }
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        backend.level = 80
        let restored = try await resumed.refresh()
        XCTAssertEqual(restored.outcome, .restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        XCTAssertEqual(backend.writes, [90,80])
    }

    func testFinalValidationBlocksWriteAndPreservesPriorReceipt() async throws {
        let c = try await ready()
        _ = try await c.apply(85)
        let prior = try Data(contentsOf:file)
        let gate = Gate()
        let resumed = try await ready { _ in try await gate.rejectSecondCheck() }
        do { _ = try await resumed.restore(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .conflict) }
        XCTAssertEqual(try Data(contentsOf:file), prior)
        XCTAssertEqual(backend.writes, [85])
    }

    func testCancellationAtFinalValidationDoesNotWrite() async throws {
        let gate = Gate()
        let c = try await ready { _ in await gate.pause(on:2) }
        let task = Task { try await c.apply(85) }
        while !(await gate.waiting) { await Task.yield() }
        task.cancel()
        await gate.resume()
        do { _ = try await task.value; XCTFail() }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        XCTAssertTrue(backend.writes.isEmpty)
    }

    func testTwoControllersCannotReleaseOrOverwriteInFlightRequest() async throws {
        let gate = Gate()
        let a = try await ready { _ in await gate.pause() }
        let b = try await ready()
        let task = Task { try await a.apply(85) }
        while !(await gate.waiting) { await Task.yield() }
        do { try await b.release(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .occupied) }
        do { _ = try await b.apply(90); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .occupied) }
        await gate.resume()
        _ = try await task.value
        do { try await b.release(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .stale) }
        _ = try await b.refresh()
        try await b.release()
        do { _ = try await a.restore(); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError, .stale) }
        XCTAssertEqual(backend.writes, [85])
    }

    func testAutomaticRestoreCannotAdoptAnotherControllersTopUpAfterRefresh() async throws {
        let a = try await ready()
        let first = try await a.apply(85)
        XCTAssertTrue(first.mayRestoreAutomatically)
        let b = try await ready()
        let full = try await b.startTopUp(expiresAt:Date().addingTimeInterval(7200))
        XCTAssertTrue(full.mayRestoreAutomatically)
        let adopted = try await a.refresh()
        XCTAssertEqual(adopted.restoreLimit,80)
        XCTAssertFalse(adopted.mayRestoreAutomatically)
        XCTAssertFalse(adopted.mayEndTopUpAutomatically)
        do { _ = try await a.restore(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.stale) }
        XCTAssertEqual(backend.writes,[85,100])
        let returned = try await b.endTopUp(automatically:true)
        XCTAssertTrue(returned.mayRestoreAutomatically)
        XCTAssertFalse(returned.mayEndTopUpAutomatically)
        XCTAssertEqual(returned.systemLimit,85)
        // Same number as A's old setting, different request ID.
        let sameValue = try await a.refresh()
        XCTAssertFalse(sameValue.mayRestoreAutomatically)
        do { _ = try await a.restore(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.stale) }
        let final = try await b.restore(automatically:true)
        XCTAssertEqual(final.outcome,.restored)
        XCTAssertFalse(final.mayRestoreAutomatically)
        XCTAssertEqual(backend.writes,[85,100,85,80])
    }

    func testRestartNeverGrantsAutomaticRestoreOfOrdinaryLimit() async throws {
        let first = try await ready()
        _ = try await first.apply(95)
        let restarted = try await ready()
        let observed = try await restarted.refresh()
        XCTAssertFalse(observed.mayRestoreAutomatically)
        let unchanged = try await restarted.apply(95)
        XCTAssertFalse(unchanged.mayRestoreAutomatically)
        do { _ = try await restarted.restore(automatically:true); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.stale) }
        XCTAssertEqual(backend.writes,[95])
        let manual = try await restarted.restore()
        XCTAssertEqual(manual.outcome,.restored)
        XCTAssertEqual(backend.writes,[95,80])
    }

    func testOnlyConfirmedLocalRequestCanAutoRestore() async throws {
        let c = try await ready()
        backend.instant = false
        let pending = try await c.apply(90)
        XCTAssertFalse(pending.mayRestoreAutomatically)
        backend.level = 90
        backend.instant = true
        let confirmed = try await c.refresh()
        XCTAssertTrue(confirmed.mayRestoreAutomatically)
        let unchanged = try await c.apply(90)
        XCTAssertTrue(unchanged.mayRestoreAutomatically)
        let restored = try await c.restore(automatically:true)
        XCTAssertEqual(restored.outcome,.restored)
        XCTAssertEqual(backend.writes,[90,80])
    }

    func testStrictResultParsing() throws {
        for o in [" 80\n","80%","80.0","80 %"] { XCTAssertEqual(try ShortcutCatalog.parse(o),80) }
        for o in ["error 80","80\n85","60%","0.8","85.9","", "100 extra", "81"] {
            XCTAssertThrowsError(try ShortcutCatalog.parse(o))
        }
    }
    func testProcessAdapterWithLocalFixture() throws {
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let tool = dir.appendingPathComponent("fixture")
        let items = try backend.discover()
        let list = backend.list.joined(separator:"\n")
        let getter = try items.identifier(for:nil)
        let set = try items.identifier(for:85)
        let source = """
        #!/bin/sh
        case "$1 $2" in
        "list --show-identifiers") echo '\(list)' ;;
        "run \(getter)") echo '80' ;;
        "run \(set)") exit 0 ;;
        *) exit 1 ;;
        esac
        """
        try source.write(to:tool,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:tool.path)
        let driver = ShortcutDriver(testExecutable:tool,timeout:3)
        let result = try driver.discover()
        XCTAssertEqual(result,items)
        XCTAssertEqual(try driver.read(result),80)
        try driver.write(85,using:result)
        XCTAssertThrowsError(try driver.write(90,using:result))
    }

    func testApplyAndShortcutDriverNeverPermitExperimentalLevels() async throws {
        let c = try await ready()
        XCTAssertEqual(LimitCatalog.trialLevels,[50,55,60,65,70,75])
        for n in LimitCatalog.trialLevels {
            do { _ = try await c.apply(n); XCTFail() }
            catch { XCTAssertEqual(error as? LimitError,.unsupported) }
            for descent in [false,true] {
                do { _ = try await c.requestTrial(n,allowDescent:descent); XCTFail() }
                catch { XCTAssertEqual(error as? LimitError,.lowPreflight) }
            }
        }
        for n in [-1,0,30,39,40,42,45,66,76,79,80,85,90,95,100,101] {
            do { _ = try await c.requestTrial(n,allowDescent:true); XCTFail() }
            catch { XCTAssertEqual(error as? LimitError,.unsupported) }
        }
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
}

extension LimitControllerTests {
    func testGuardReturnsImmediateLevelOnce() async throws {
        for prior in [80,85,90,95] {
            let app = try await ready()
            if prior != 80 { _ = try await app.apply(prior) }
            let token=UUID()
            _ = try await app.startTopUp(expiresAt:Date().addingTimeInterval(3600),requestID:token)
            let child=try await ready()
            let count=backend.writes.count
            for (id,n) in [(UUID(),prior),(token,100),(token,prior==85 ? 80:85)] {
                do { _ = try await child.returnGuardedTopUp(id:id,prior:n); XCTFail("invalid lease") }
                catch TopUpError.manualRecovery { }
            }
            _ = try await child.connectGuardedTopUp(id:token,prior:prior)
            let owned=try await child.guardOwnsTopUp(id:token,prior:prior)
            XCTAssertTrue(owned)
            let r=try await child.returnGuardedTopUp(id:token,prior:prior)
            XCTAssertEqual(r.systemLimit,prior)
            XCTAssertNil(r.topUpExpiresAt)
            XCTAssertEqual(r.restoreLimit,prior==80 ? nil : 80)
            do { _ = try await child.returnGuardedTopUp(id:token,prior:prior); XCTFail("replay") }
            catch TopUpError.manualRecovery { }
            XCTAssertEqual(backend.writes.count,count+1)
            if prior != 80 { _ = try await child.restore() }
        }
    }
    func testGuardDoesNotOverrideExternalValue() async throws {
        let app=try await ready(), token=UUID()
        _ = try await app.startTopUp(expiresAt:Date().addingTimeInterval(3600),requestID:token)
        let child=try await ready()
        backend.level=95
        let r=try await child.returnGuardedTopUp(id:token,prior:80)
        XCTAssertEqual(r.outcome,.outsideChange)
        XCTAssertEqual(backend.writes,[100])
    }
    func testGuardRequiresConfirmedStart() async throws {
        let app=try await ready(), token=UUID()
        backend.instant=false
        _ = try await app.startTopUp(expiresAt:Date().addingTimeInterval(3600),requestID:token)
        backend.level=100
        do { _ = try await app.guardOwnsTopUp(id:token,prior:80); XCTFail("pending") }
        catch LimitError.pending { }
        do { _ = try await app.returnGuardedTopUp(id:token,prior:80); XCTFail("pending") }
        catch TopUpError.manualRecovery { }
        XCTAssertEqual(backend.writes,[100])
    }
    func testGuardRechecksAndRejectsChangedOwner() async throws {
        let app=try await ready(), token=UUID(), gate=Gate()
        _ = try await app.startTopUp(expiresAt:Date().addingTimeInterval(3600),requestID:token)
        let child=try await ready { _ in try await gate.rejectSecondCheck() }
        do { _ = try await child.returnGuardedTopUp(id:token,prior:80); XCTFail("owner changed") }
        catch LimitError.conflict { }
        XCTAssertEqual(backend.writes,[100])
        _ = try await app.endTopUp(automatically:true)
        let stale=try await child.guardOwnsTopUp(id:token,prior:80)
        XCTAssertFalse(stale)
    }
}
extension LimitControllerTests {
    func testReturnRegistrationGate() {
        for r:PowerRegistration in [.unknown,.ambiguous,.limit(80),.limit(95)] {
            XCTAssertFalse(TopUpRecovery.allowed(level:100,registration:r,full:.notObserved,modern:true))
        }
        for r:PowerRegistration in [.none,.limit(100)] {
            XCTAssertTrue(TopUpRecovery.allowed(level:100,registration:r,full:.notObserved,modern:true))
            for f:FullRequest in [.requested,.unknown] {
                XCTAssertFalse(TopUpRecovery.allowed(level:100,registration:r,full:f,modern:true))
            }
        }
    }
}
