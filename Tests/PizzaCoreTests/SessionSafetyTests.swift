// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

/// A volatile preference and a separately delayed power service. No hardware or disk access.
private final class SafetyPort: SessionPort {
    enum Fault { case refused, ambiguousBeforeSave, ambiguousAfterSave, delayedSave }
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var uptime = 36_000.0
    var percent = 80
    var onAC = true
    var current=0
    var charging=false
    var connected = true
    var temperature: Double? = 35
    var age = 0.0
    var hasSample = true
    var registration: PowerRegistration = .limit(80)
    var full = FullRequest.notObserved
    var normal = true
    var available = true
    var value: Int? = 80
    var journal: JournalView = .absent
    private(set) var writes = [[Int]]()
    var notifications = [Int]()
    func remindRegistration(_ receipt: SessionReceipt) { notifications.append(receipt.target) }
    var changeFault: Fault?
    var failReplacement: Int?
    var afterRestoreIntent: ((SafetyPort) -> Void)?
    var duringChange: ((SafetyPort) -> Void)?
    var beforeFinalRead: ((SafetyPort) -> Void)?
    private var reads = 0
    private var replacements = 0

    func read() -> SessionInput {
        reads += 1
        if reads == 2 { beforeFinalRead?(self) }
        let row = Sample(date: time, percent: percent, onAC: onAC, charging: charging,
                         temperatureC: temperature, cycles: 10, millivolts: 11800, milliamps: current,
                         externalConnected: connected, rawCurrent: percent * 50, rawMax: 5000,
                         registryUpdatedAt: time.addingTimeInterval(-age),
                         temperatureSource: "AppleSmartBattery.Temperature",
                         adapterWatts: 65, systemLoadWatts: 25, inputWatts: 25,
                         batteryWatts: 0, fullyCharged: false)
        return SessionInput(time: time, uptime: uptime, sample: hasSample ? row : nil,
                            registration: registration, full: full, normal: normal,
                            available: available, value: value)
    }

    func load() -> JournalView { journal }
    func replace(_ expected: SessionReceipt?, with next: SessionReceipt?) throws {
        replacements += 1
        if replacements == failReplacement { throw SessionJournal.Failure.unavailable }
        guard journal == (expected.map(JournalView.record) ?? .absent) else {
            throw SessionJournal.Failure.stale
        }
        journal = next.map(JournalView.record) ?? .absent
        if next?.phase == .restoring { afterRestoreIntent?(self) }
    }

    func change(_ expected: Int, to next: Int) -> Int {
        writes.append([expected, next])
        guard value == expected else { return 0 }
        let fault = changeFault
        changeFault = nil
        switch fault {
        case .refused: return 0
        case .ambiguousBeforeSave: return -1
        case .delayedSave: return 1
        case .ambiguousAfterSave, nil: break
        }
        value = next
        duringChange?(self)
        return fault == .ambiguousAfterSave ? -1 : 1
    }

    func advance(_ seconds: Double = 10) {
        time.addTimeInterval(seconds)
        uptime += seconds
    }
}

final class SessionSafetyTests: XCTestCase {
    private let targets = [50, 55, 60, 65, 70, 75]

    /// Advance a virtual clock with no waiting and stop on the first unexpected state.
    private func runTicks(_ count: Int, _ port: SafetyPort, _ engine: SessionEngine,
                          expecting expected: SessionResult, file: StaticString = #filePath,
                          line: UInt = #line) {
        for index in 1...count {
            port.advance()
            let observed = engine.tick()
            if observed != expected {
                XCTFail("Tick \(index) expected \(expected), saw \(observed) — \(engine.reason)",
                        file: file, line: line)
                return
            }
        }
    }

    func testFiftyPercentSessionChecksBothReadbacksBeforeFinishing() {
        let port = SafetyPort()
        let engine = SessionEngine(port: port)
        XCTAssertEqual(engine.start(target: 50, descent: true), .waiting)
        XCTAssertEqual(port.writes, [[80, 50]])
        XCTAssertEqual(port.value, 50)
        XCTAssertEqual(port.registration, .limit(80))
        port.advance()
        port.registration = .limit(50)
        XCTAssertEqual(engine.tick(), .monitoring)
        port.advance()
        XCTAssertEqual(engine.tick(), .monitoring)
        XCTAssertEqual(port.writes, [[80, 50]])
        port.advance()
        _ = engine.tick(stop: true)
        XCTAssertEqual(port.writes, [[80, 50], [50, 80]])
        XCTAssertEqual(port.value, 80)
        port.advance()
        port.registration = .limit(80)
        XCTAssertEqual(engine.tick(), .restored)
        XCTAssertEqual(port.journal, .absent)
        port.advance()
        _ = engine.tick(stop: true)
        XCTAssertEqual(port.writes, [[80, 50], [50, 80]])
    }

    func testInvalidTargetOrMissingDescentConsentNeverWrites() {
        for target in [Int.min, 0, 40, 45, 49, 51, 74, 76, 80, 100, Int.max] {
            let port = SafetyPort()
            _ = SessionEngine(port: port).start(target: target, descent: true)
            XCTAssertTrue(port.writes.isEmpty, "Invalid target \(target)")
        }
        let port = SafetyPort()
        _ = SessionEngine(port: port).start(target: 50, descent: false)
        XCTAssertTrue(port.writes.isEmpty)
    }

    func testNoNewLimitFromIncompleteOrConflictingInputs() {
        let cases: [(String, (SafetyPort) -> Void)] = [
            ("stale", { $0.age = 181 }), ("future", { $0.age = -10 }),
            ("missing telemetry", { $0.hasSample = false }),
            ("unplugged", { $0.connected = false; $0.onAC = false }),
            ("unknown temperature", { $0.temperature = nil }),
            ("heat", { $0.normal = false }), ("hot battery", { $0.temperature = 45 }),
            ("unknown override", { $0.full = .unknown }),
            ("calibration", { $0.full = .requested }),
            ("conflict", { $0.available = false }),
            ("unreadable setting", { $0.value = nil }),
            ("mismatched setting", { $0.value = 85 }),
            ("different owner", { $0.registration = .limit(85) }),
            ("no owner", { $0.registration = .none }),
            ("multiple owners", { $0.registration = .ambiguous }),
            ("unknown registration", { $0.registration = .unknown }),
            ("invalid journal", { $0.journal = .invalid })
        ]
        for (name, setup) in cases {
            let port = SafetyPort()
            setup(port)
            let engine = SessionEngine(port: port)
            _ = engine.start(target: 50, descent: true)
            port.advance()
            _ = engine.tick()
            XCTAssertTrue(port.writes.isEmpty, name)
        }
    }

    func testInterruptedSessionDoesNotReassertLowLimit() {
        let cases: [(String, (SafetyPort) -> Void)] = [
            ("thermal pressure", { $0.normal = false }),
            ("hot battery", { $0.temperature = 45 }),
            ("sleep", { $0.advance(120) }),
            ("connection lost", { $0.connected = false; $0.onAC = false }),
            ("stale", { $0.age = 181 }),
            ("override", { $0.full = .requested }),
            ("unknown override", { $0.full = .unknown }),
            ("owner lost", { $0.available = false }),
            ("ambiguous", { $0.registration = .ambiguous }),
            ("registration drift", { $0.registration = .limit(65) }),
            ("setting changed", { $0.value = 85; $0.registration = .limit(85) })
        ]
        for (name, interrupt) in cases {
            let port = SafetyPort()
            let engine = SessionEngine(port: port)
            _ = engine.start(target: 50, descent: true)
            port.registration = .limit(50)
            port.advance()
            XCTAssertEqual(engine.tick(), .monitoring, name)
            port.advance()
            interrupt(port)
            XCTAssertNotEqual(engine.tick(), .monitoring, name)
            for _ in 0..<3 {
                port.advance()
                _ = engine.tick()
            }
            switch name {
            case "setting changed", "ambiguous", "registration drift":
                XCTAssertEqual(port.writes, [[80, 50]], name)
            case "override", "unknown override":
                XCTAssertEqual(port.writes, [[80, 50]], name)
                port.full = .notObserved
                port.advance()
                _ = engine.tick()
                XCTAssertEqual(port.writes, [[80, 50], [50, 80]], name)
            default:
                XCTAssertEqual(port.writes, [[80, 50], [50, 80]], name)
            }
        }
    }

    func testSlowRegistrationDoesNotTriggerAnotherRequest() {
        let port = SafetyPort()
        let engine = SessionEngine(port: port)
        XCTAssertEqual(engine.start(target: 50, descent: true), .waiting)
        for _ in 0..<35 {
            port.advance()
            XCTAssertNotEqual(engine.tick(), .monitoring)
        }
        XCTAssertEqual(port.writes, [[80, 50], [50, 80]])
    }

    func testRestartCannotReplayPendingRequestOrOverwriteExternalValue() {
        for value: Int? in [nil, 50, 80, 85] {
            let port = SafetyPort()
            port.value = value
            port.registration = value.map(PowerRegistration.limit) ?? .unknown
            port.journal = .record(SessionReceipt(id: UUID(), target: 50,
                started: port.time.addingTimeInterval(-120), phase: .pending))
            let engine = SessionEngine(port: port)
            _ = engine.recover()
            port.advance()
            _ = engine.tick()
            if value == 50 {
                XCTAssertTrue(port.writes.isEmpty || port.writes == [[50, 80]])
            } else {
                XCTAssertTrue(port.writes.isEmpty)
            }
        }
    }

    func testAllTargetsCompleteSeventyMinutesThenReleaseAfterBothReadbacks() {
        for target in targets {
            let port = SafetyPort()
            port.percent = target
            let engine = SessionEngine(port: port)
            XCTAssertEqual(engine.start(target: target, descent: false), .waiting)
            // Saved preference alone must not start the observation clock.
            runTicks(27, port, engine, expecting: .waiting)
            XCTAssertFalse(engine.hold.started)
            port.registration = .limit(target)
            runTicks(420, port, engine, expecting: .monitoring)
            XCTAssertEqual(engine.hold.elapsed, 4190)
            XCTAssertEqual(port.writes, [[80, target]])
            port.advance()
            XCTAssertEqual(engine.tick(), .restoring)
            XCTAssertEqual(engine.hold.target, target)
            XCTAssertEqual(engine.hold.elapsed, 4200)
            XCTAssertTrue(engine.hold.finished)
            XCTAssertEqual(engine.hold.assessment.validSeconds, 3600)
            XCTAssertEqual(engine.hold.assessment.status, .inconclusive)
            let simulation = HoldAssessment.evaluate(engine.hold.rows, adapterSwitching: false, target: target)
            XCTAssertEqual(simulation.status, .consistent)
            XCTAssertEqual(port.value, 80)
            runTicks(28, port, engine, expecting: .restoring)
            XCTAssertNotEqual(port.journal, .absent)
            port.registration = .limit(80)
            runTicks(1, port, engine, expecting: .restored)
            XCTAssertEqual(port.journal, .absent)
            _ = engine.start(target: target, descent: false)
            _ = engine.recover()
            XCTAssertEqual(port.writes, [[80, target], [target, 80]])
        }
    }

    func testFourHourCeilingAppliesEvenWithoutReachingTarget() {
        for target in targets {
            let port = SafetyPort()
            let engine = SessionEngine(port: port)
            XCTAssertEqual(engine.start(target: target, descent: true), .waiting)
            port.registration = .limit(target)
            runTicks(1439, port, engine, expecting: .monitoring)
            XCTAssertFalse(engine.hold.started)
            XCTAssertEqual(port.writes, [[80, target]])
            runTicks(1, port, engine, expecting: .restoring)
            port.registration = .limit(80)
            runTicks(1, port, engine, expecting: .restored)
            XCTAssertEqual(port.journal, .absent)
            XCTAssertEqual(port.writes, [[80, target], [target, 80]])
        }
    }

    func testDelayedPreferenceAndServiceMustConvergeInEitherOrder() {
        for target in targets {
            for preferenceFirst in [true, false] {
                let port = SafetyPort()
                let engine = SessionEngine(port: port)
                _ = engine.start(target: target, descent: true)
                port.registration = .limit(target)
                runTicks(1, port, engine, expecting: .monitoring)
                port.changeFault = .delayedSave
                port.advance()
                XCTAssertEqual(engine.tick(stop: true), .restoring)
                if preferenceFirst { port.value = 80 } else { port.registration = .limit(80) }
                runTicks(15, port, engine, expecting: .restoring)
                XCTAssertNotEqual(port.journal, .absent)
                port.value = 80
                port.registration = .limit(80)
                runTicks(1, port, engine, expecting: .restored)
                XCTAssertEqual(port.journal, .absent)
                XCTAssertEqual(port.writes, [[80, target], [target, 80]])
            }
        }
    }

    func testFiveMinuteRestoreTimeoutPreservesReceiptUntilFreshRecovery() {
        for target in targets {
            let port = SafetyPort()
            let engine = SessionEngine(port: port)
            _ = engine.start(target: target, descent: true)
            port.registration = .limit(target)
            runTicks(1, port, engine, expecting: .monitoring)
            port.advance()
            XCTAssertEqual(engine.tick(stop: true), .restoring)
            let saved = port.journal
            guard case .record(let receipt) = saved else { return XCTFail("Missing recovery record") }
            XCTAssertEqual(receipt.phase, .restoring)
            runTicks(29, port, engine, expecting: .restoring)
            runTicks(1, port, engine, expecting: .uncertain)
            port.registration = .limit(80)
            runTicks(3, port, engine, expecting: .uncertain)
            XCTAssertEqual(port.journal, saved)
            XCTAssertEqual(SessionEngine(port: port).recover(), .restored)
            XCTAssertEqual(port.journal, .absent)
            XCTAssertEqual(port.writes, [[80, target], [target, 80]])
        }
    }

    func testFinalPreflightChangesCancelBeforeAnyWrite() {
        let changes: [(SafetyPort) -> Void] = [
            { $0.full = .requested }, { $0.available = false }, { $0.normal = false },
            { $0.connected = false }, { $0.registration = .limit(85) },
            { $0.value = 90 }, { $0.percent = 79 }, { $0.advance(60) },
            { $0.time.addTimeInterval(10) }, { $0.temperature = 40 }
        ]
        for target in targets {
            for change in changes {
                let port = SafetyPort()
                port.beforeFinalRead = change
                let engine = SessionEngine(port: port)
                XCTAssertEqual(engine.start(target: target, descent: true), .denied)
                XCTAssertTrue(port.writes.isEmpty)
                XCTAssertEqual(port.journal, .absent)
                _ = engine.start(target: target, descent: true)
                XCTAssertTrue(port.writes.isEmpty)
            }
        }
    }

    func testAmbiguousLoweringAndRestoreAreNeverRetried() {
        for target in targets {
            for fault in [SafetyPort.Fault.refused, .ambiguousBeforeSave, .ambiguousAfterSave] {
                let port = SafetyPort()
                let engine = SessionEngine(port: port)
                port.changeFault = fault
                let result = engine.start(target: target, descent: true)
                switch fault {
                case .refused:
                    XCTAssertEqual(result, .denied)
                    XCTAssertEqual(port.journal, .absent)
                case .ambiguousBeforeSave:
                    XCTAssertEqual(result, .uncertain)
                    XCTAssertNotEqual(port.journal, .absent)
                case .ambiguousAfterSave:
                    XCTAssertEqual(result, .restoring)
                    runTicks(1, port, engine, expecting: .restored)
                    XCTAssertEqual(port.journal, .absent)
                case .delayedSave: XCTFail("Unexpected fixture")
                }
                _ = engine.start(target: target, descent: true)
                _ = engine.tick(stop: true)
                let expected = fault == .ambiguousAfterSave ? [[80, target], [target, 80]] : [[80, target]]
                XCTAssertEqual(port.writes, expected)
            }
            let port = SafetyPort()
            let engine = SessionEngine(port: port)
            _ = engine.start(target: target, descent: true)
            port.registration = .limit(target)
            runTicks(1, port, engine, expecting: .monitoring)
            port.changeFault = .ambiguousAfterSave
            port.advance()
            XCTAssertEqual(engine.tick(stop: true), .restoring)
            runTicks(3, port, engine, expecting: .restoring)
            port.registration = .limit(80)
            runTicks(1, port, engine, expecting: .restored)
            XCTAssertEqual(port.writes, [[80, target], [target, 80]])
        }
    }

    func testReceiptFailuresAtEveryPhaseDoNotLoseRecoveryAuthority() {
        for target in targets {
            for stage in 1...4 {
                let port = SafetyPort()
                let engine = SessionEngine(port: port)
                port.failReplacement = stage
                let state = engine.start(target: target, descent: true)
                switch stage {
                case 1: // Pending receipt could not be established.
                    XCTAssertEqual(state, .denied)
                    XCTAssertTrue(port.writes.isEmpty)
                case 2: // Active receipt failed. Roll back using the intact pending receipt.
                    XCTAssertEqual(state, .restoring)
                    runTicks(1, port, engine, expecting: .restored)
                case 3, 4: // Restore intent or final cleanup failed.
                    port.registration = .limit(target)
                    runTicks(1, port, engine, expecting: .monitoring)
                    port.advance()
                    _ = engine.tick(stop: true)
                    port.registration = .limit(80)
                    runTicks(1, port, engine, expecting: .uncertain)
                    XCTAssertNotEqual(port.journal, .absent)
                    if stage == 3 { XCTAssertEqual(port.writes, [[80, target]]) }
                    let recovery = SessionEngine(port: port)
                    _ = recovery.recover()
                    runTicks(1, port, recovery, expecting: .restored)
                default: XCTFail("Unexpected phase")
                }
                XCTAssertEqual(port.journal, .absent)
                if stage > 1 { XCTAssertEqual(port.writes, [[80, target], [target, 80]]) }
            }
        }
    }

    func testCrashDuringAllReceiptPhasesCannotReplayLowRequest() {
        for target in targets {
            for phase in [SessionReceipt.Phase.pending, .active, .restoring, .external] {
                for value in [target, 80, 95] {
                    let port = SafetyPort()
                    port.journal = .record(SessionReceipt(id: UUID(), target: target,
                        started: port.time.addingTimeInterval(-180), phase: phase))
                    port.registration = .limit(value)
                    port.value = value
                    let engine = SessionEngine(port: port)
                    _ = engine.recover()
                    if value == target && phase != .external {
                        port.registration = .limit(80)
                        runTicks(1, port, engine, expecting: .restored)
                        XCTAssertEqual(port.writes, [[target, 80]])
                        XCTAssertEqual(port.journal, .absent)
                    } else {
                        XCTAssertTrue(port.writes.isEmpty)
                        XCTAssertEqual(port.value, value)
                    }
                    let before = port.writes
                    _ = engine.recover()
                    _ = engine.start(target: target, descent: true)
                    XCTAssertEqual(port.writes, before)
                }
            }
        }
    }

    func testEarlyCutoffsDuringRegistrationDelay() {
        for n in targets {
            for above in [true,false] {
                let port=SafetyPort(), e:SessionEngine
                e=SessionEngine(port:port)
                XCTAssertEqual(e.start(target:n,descent:true),.waiting)
                port.percent=above ? n+4 : n-3
                port.charging=above
                port.current=above ? 340 : -350
                if above { runTicks(17,port,e,expecting:.waiting) }
                port.advance()
                XCTAssertEqual(e.tick(),.restoring)
                XCTAssertEqual(port.writes,[[80,n],[n,80]])
            }
        }
    }

    func testUncertainRegistrationCannotCauseASecondWrite() {
        for n in targets {
            let port=SafetyPort()
            let e=SessionEngine(port:port)
            XCTAssertEqual(e.start(target:n,descent:true),.waiting)
            port.registration = .unknown
            port.advance()
            XCTAssertEqual(e.tick(),.restoring)
            runTicks(29,port,e,expecting:.restoring)
            port.advance()
            XCTAssertEqual(e.tick(),.uncertain)
            XCTAssertEqual(port.writes,[[80,n]])
            XCTAssertNotEqual(port.journal,.absent)
        }
    }

    func testIndependentNonDischargingPath() {
        for n in targets {
            let port=SafetyPort()
            port.percent=n-2
            port.current=1000
            port.charging=true
            let e=SessionEngine(port:port)
            XCTAssertEqual(e.start(target:n,descent:false),.waiting)
            port.registration = .limit(n)
            port.advance()
            XCTAssertEqual(e.tick(),.monitoring)
            XCTAssertEqual(e.tick(stop:true),.restoring)
            port.registration = .limit(80)
            port.advance()
            XCTAssertEqual(e.tick(),.restored)
            XCTAssertEqual(port.writes,[[80,n],[n,80]])
        }
    }

    // Simulate an idle laptop with a registered 80% limit.
    private func syntheticBaseline() -> SafetyPort {
        let p = SafetyPort()
        p.value = 80
        p.registration = .limit(80)
        p.percent = 80
        p.current = 0
        p.temperature = 32.0
        p.full = .notObserved
        return p
    }

    func testSyntheticBaselineRefusalAndNoConsentDoNotRepeat() {
        for allowed in [false, true] {
            let p = syntheticBaseline()
            let e = SessionEngine(port:p)
            p.changeFault = .refused
            XCTAssertEqual(e.start(target: 50, descent: allowed), .denied)
            _ = e.start(target: 50, descent: true)
            _ = e.tick()
            XCTAssertEqual(p.writes, allowed ? [[80,50]] : [])
            XCTAssertEqual(p.value, 80)
            XCTAssertEqual(p.registration, .limit(80))
            XCTAssertEqual(p.journal, .absent)
        }
    }

    func testSyntheticBaselineExternalPolicyAfterAmbiguousLoweringSurvivesRestart() {
        for target in targets {
            let p = syntheticBaseline()
            p.changeFault = .ambiguousAfterSave
            p.duringChange = { $0.value = 95 }
            let e = SessionEngine(port: p)
            XCTAssertEqual(e.start(target: target, descent: true), .external)
            p.value = target
            p.registration = .limit(target)
            XCTAssertEqual(SessionEngine(port: p).recover(), .external)
            XCTAssertEqual(p.writes, [[80,target]])
        }
    }

    func testSyntheticBaselineExternalRegistrationDuringRestoreSurvivesRestart() {
        for target in targets {
            for registration in [PowerRegistration.ambiguous, .limit(95)] {
                let p = syntheticBaseline()
                let e = SessionEngine(port: p)
                XCTAssertEqual(e.start(target: target, descent: true), .waiting)
                p.registration = .limit(target)
                p.advance()
                XCTAssertEqual(e.tick(stop:true), .restoring)
                p.advance()
                p.registration = registration
                XCTAssertEqual(e.tick(), .external)
                p.value = target
                p.registration = .limit(target)
                XCTAssertEqual(SessionEngine(port:p).recover(), .external)
                XCTAssertEqual(p.writes, [[80,target], [target,80]])
                p.value = 80
                p.registration = .limit(80)
                XCTAssertEqual(SessionEngine(port:p).recover(), .restored)
                XCTAssertEqual(p.journal, .absent)
                XCTAssertEqual(p.writes.count, 2)
            }
        }
    }

    func testSyntheticBaselineChangeWhileSavingRestoreIntentStopsWrite() {
        for target in targets {
            let p = syntheticBaseline()
            let e = SessionEngine(port: p)
            XCTAssertEqual(e.start(target: target, descent: true), .waiting)
            p.registration = .limit(target)
            p.afterRestoreIntent = { $0.registration = .limit(95) }
            p.advance()
            XCTAssertEqual(e.tick(stop:true), .external)
            XCTAssertEqual(p.writes, [[80,target]])
            p.registration = .limit(target)
            XCTAssertEqual(SessionEngine(port:p).recover(), .external)
            XCTAssertEqual(p.writes.count, 1)
        }
    }

    func testSyntheticBaselineTransientReadFailureOnlyAllowsSafeRestoration() {
        for target in targets {
            let p = syntheticBaseline()
            let e = SessionEngine(port:p)
            XCTAssertEqual(e.start(target:target,descent:true), .waiting)
            p.registration = .limit(target)
            p.value = nil
            runTicks(3,p,e,expecting:.restoring)
            XCTAssertEqual(p.writes, [[80,target]])
            p.value = target
            p.full = .requested
            runTicks(2,p,e,expecting:.restoring)
            XCTAssertEqual(p.writes, [[80,target]])
            p.full = .notObserved
            runTicks(1,p,e,expecting:.restoring)
            XCTAssertEqual(p.writes, [[80,target], [target,80]])
            p.registration = .limit(80)
            runTicks(1,p,e,expecting:.restored)
        }
    }

    func testSyntheticBaselinePersistentReadFailurePreservesReceipt() {
        let p = syntheticBaseline()
        let e = SessionEngine(port:p)
        XCTAssertEqual(e.start(target:50,descent:true), .waiting)
        p.value = nil
        p.registration = .limit(50)
        runTicks(30,p,e,expecting:.restoring)
        runTicks(1,p,e,expecting:.uncertain)
        XCTAssertEqual(p.writes, [[80,50]])
        XCTAssertNotEqual(p.journal, .absent)
    }

    func testSyntheticBaselineExternalRegistrationEvenWithMissingValue() {
        let p = syntheticBaseline()
        let e = SessionEngine(port:p)
        XCTAssertEqual(e.start(target:50,descent:true), .waiting)
        p.value = nil
        p.registration = .limit(95)
        runTicks(1,p,e,expecting:.external)
        p.value = 50
        p.registration = .limit(50)
        XCTAssertEqual(SessionEngine(port:p).recover(), .external)
        XCTAssertEqual(p.writes, [[80,50]])
    }

    func testSyntheticBaselineExternalLimitDuringRecoveryPromptIsNotForgotten() {
        let p = syntheticBaseline()
        let e = SessionEngine(port:p)
        XCTAssertEqual(e.start(target:50,descent:true), .waiting)
        p.registration = .limit(95)
        let beforeConfirmation = p.read()
        p.registration = .limit(50)
        XCTAssertEqual(SessionEngine(port:p).recover(firstReading:beforeConfirmation), .external)
        XCTAssertEqual(SessionEngine(port:p).recover(), .external)
        XCTAssertEqual(p.writes, [[80,50]])
    }

    func testSyntheticBaselineNoWritesOnAmbiguousRestoreRecheck() {
        let p = syntheticBaseline()
        let e = SessionEngine(port:p)
        XCTAssertEqual(e.start(target:50,descent:true), .waiting)
        p.registration = .limit(50)
        p.afterRestoreIntent = { $0.registration = .unknown }
        p.advance()
        XCTAssertEqual(e.tick(stop:true), .restoring)
        XCTAssertEqual(p.writes, [[80,50]])
        p.registration = .limit(95)
        runTicks(1,p,e,expecting:.external)
        XCTAssertEqual(p.writes, [[80,50]])
    }

    func testRegistrationCheck75RequiresIdleEightyAtBothPreflights() {
        let changes: [(SafetyPort) -> Void] = [
            { $0.percent = 79 }, { $0.percent = 75 }, { $0.current = -1 },
            { $0.charging = true; $0.current = 1 }, { $0.charging = true },
            { $0.value = 75 }, { $0.registration = .limit(75) },
            { $0.temperature = 40 }, { $0.full = .requested }, { $0.onAC = false },
            { $0.available = false }, { $0.age = 181 }
        ]
        for change in changes {
            for lastRead in [false, true] {
                let p = syntheticBaseline()
                if lastRead { p.beforeFinalRead = change } else { change(p) }
                let e = SessionEngine(port: p)
                XCTAssertEqual(e.startRegistrationCheck75(), .denied)
                XCTAssertTrue(p.writes.isEmpty)
                XCTAssertEqual(p.journal, .absent)
                XCTAssertNil(e.registration75)
            }
        }
    }

    func testLongObservationReleasesControlAndRestoresOnlyOnExplicitRecovery() {
        let port = syntheticBaseline()
        let engine = SessionEngine(port: port)
        XCTAssertEqual(engine.startLongObservation50(descending: true), .waiting)
        port.registration = .limit(50)
        port.advance()
        XCTAssertEqual(engine.tick(), .observing)
        guard case let .record(receipt) = port.journal else { return XCTFail("Missing recovery record") }
        XCTAssertEqual(receipt.phase, .observing)
        port.percent = 45
        port.advance(86_400)
        XCTAssertEqual(engine.tick(stop: true), .observing)
        XCTAssertEqual(port.writes, [[80, 50]])
        let recovery = SessionEngine(port: port)
        XCTAssertEqual(recovery.recover(), .restoring)
        port.registration = .limit(80)
        port.advance()
        XCTAssertEqual(recovery.tick(), .restored)
        XCTAssertEqual(port.writes, [[80, 50], [50, 80]])
        XCTAssertEqual(port.journal, .absent)
    }

    func testRegistrationCheck75RestoresOnFirstPairedReadingWithoutHold() {
        let p = syntheticBaseline()
        let e = SessionEngine(port: p)
        XCTAssertEqual(e.startRegistrationCheck75(), .waiting)
        XCTAssertEqual(p.writes, [[80,75]])
        XCTAssertNil(e.registration75)
        p.registration = .limit(75)
        p.advance(1)
        XCTAssertEqual(e.tick(), .restoring)
        XCTAssertEqual(e.registration75?.value, 75)
        XCTAssertEqual(e.registration75?.registration, .limit(75))
        XCTAssertEqual(e.registration75?.sample?.milliamps, 0)
        XCTAssertEqual(e.registration75?.sample?.percent, 80)
        XCTAssertEqual(p.writes, [[80,75], [75,80]])
        XCTAssertFalse(e.hold.started)
        // A saved 80 alone does not verify the power service has restored it.
        runTicks(2, p, e, expecting: .restoring)
        XCTAssertNotEqual(p.journal, .absent)
        p.registration = .limit(80)
        runTicks(1, p, e, expecting: .restored)
        XCTAssertEqual(p.value, 80)
        XCTAssertEqual(p.journal, .absent)
        XCTAssertEqual(e.registration75?.registration, .limit(75))
        _ = e.startRegistrationCheck75()
        _ = e.tick(stop: true)
        XCTAssertEqual(p.writes, [[80,75], [75,80]])
    }

    func testRegistrationCheck75SixtySecondTimeoutNeverClaimsSuccess() {
        let p = syntheticBaseline()
        let e = SessionEngine(port: p)
        XCTAssertEqual(e.startRegistrationCheck75(), .waiting)
        runTicks(5, p, e, expecting: .waiting)
        p.advance(9)
        XCTAssertEqual(e.tick(), .waiting)
        XCTAssertEqual(p.writes, [[80,75]])
        p.advance(1)
        XCTAssertEqual(e.tick(), .restoring)
        XCTAssertEqual(p.writes, [[80,75], [75,80]])
        XCTAssertNil(e.registration75)
        XCTAssertFalse(e.hold.started)
        // A late 75 after the restore request cannot count as a pass.
        p.registration = .limit(75)
        runTicks(1, p, e, expecting: .restoring)
        p.registration = .limit(80)
        runTicks(1, p, e, expecting: .restored)
        XCTAssertNil(e.registration75)
        XCTAssertEqual(p.writes.count, 2)
    }

    func testRegistrationCheck75DischargeOrLevelDropStopsBeforeRegistration() {
        let changes: [(SafetyPort) -> Void] = [{ $0.current = -1 }, { $0.percent = 79 }]
        for change in changes {
            let p = syntheticBaseline()
            let e = SessionEngine(port: p)
            XCTAssertEqual(e.startRegistrationCheck75(), .waiting)
            change(p)
            p.advance(1)
            XCTAssertEqual(e.tick(), .restoring)
            XCTAssertEqual(p.writes, [[80,75], [75,80]])
            runTicks(1, p, e, expecting: .restored)
            XCTAssertNil(e.registration75)
            XCTAssertFalse(e.hold.started)
        }
    }

    func testRegistrationCheck75StopBeforeRegistrationRestoresOnce() {
        let p = syntheticBaseline()
        let e = SessionEngine(port: p)
        XCTAssertEqual(e.startRegistrationCheck75(), .waiting)
        p.advance(1)
        XCTAssertEqual(e.tick(stop: true), .restoring)
        p.advance(1)
        XCTAssertEqual(e.tick(stop: true), .restored)
        XCTAssertEqual(p.writes, [[80,75], [75,80]])
        XCTAssertEqual(p.journal, .absent)
        XCTAssertNil(e.registration75)
        XCTAssertFalse(e.hold.started)
    }

    func testRegistrationCheck75RefusalCannotReplayLowering() {
        let p = syntheticBaseline()
        p.changeFault = .refused
        let e = SessionEngine(port: p)
        XCTAssertEqual(e.startRegistrationCheck75(), .denied)
        _ = e.startRegistrationCheck75()
        _ = e.start(target: 75, descent: true)
        _ = e.tick()
        XCTAssertEqual(p.writes, [[80,75]])
        XCTAssertEqual(p.value, 80)
        XCTAssertEqual(p.registration, .limit(80))
        XCTAssertEqual(p.journal, .absent)
        XCTAssertNil(e.registration75)
    }

    func testRegistrationCheck75CompetingPolicyNeverOverwrittenOnRestart() {
        let changes: [(SafetyPort) -> Void] = [
            { $0.registration = .ambiguous }, { $0.registration = .limit(95) },
            { $0.value = 95; $0.registration = .limit(75) }
        ]
        for change in changes {
            let p = syntheticBaseline()
            let e = SessionEngine(port: p)
            XCTAssertEqual(e.startRegistrationCheck75(), .waiting)
            change(p)
            p.advance(1)
            XCTAssertEqual(e.tick(), .external)
            XCTAssertNil(e.registration75)
            p.value = 75
            p.registration = .limit(75)
            XCTAssertEqual(SessionEngine(port: p).recover(), .external)
            XCTAssertEqual(p.writes, [[80,75]])
        }
    }
}

extension SessionSafetyTests {
    func testResumeOnlyAuthorizedObservationAndCooldown() {
        let p = SafetyPort(); p.percent = 50
        let r = SessionReceipt(id:UUID(),target:50,started:p.time,phase:.observing)
        p.journal = .record(r)
        XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:UUID()),.denied)
        let e = SessionEngine(port:p)
        XCTAssertEqual(e.resume50(authorizedID:r.id),.waiting)
        p.registration = .limit(50)
        XCTAssertEqual(e.tick(),.observing)
        guard case .record(let updated) = p.journal else { return XCTFail() }
        XCTAssertEqual(updated.id,r.id)
        XCTAssertEqual(updated.lastAutomaticAttempt,p.time)
        p.value=80; p.registration = .limit(80)
        XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:r.id),.denied)
        XCTAssertEqual(p.writes,[[80,50]])
        p.time.addTimeInterval(3601)
        XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:r.id),.waiting)
    }
    func testAutoRefusesDriftAndRetainsObservation() {
        let changes:[(SafetyPort)->Void] = [
            { $0.value=100 }, { $0.registration = .unknown }, { $0.registration = .none },
            { $0.registration = .ambiguous }, { $0.temperature=40 }, { $0.available=false },
            { $0.full = .requested }, { $0.full = .unknown }, { $0.connected=false },
            { $0.age=999 }, { $0.percent=51 }, { $0.percent=80 }, { $0.percent=81 }, { $0.current = -100 }, { $0.normal=false }]
        for change in changes {
            for late in [true,false] {
                let p = SafetyPort(); p.percent = 50
                let r = SessionReceipt(id:UUID(),target:50,started:p.time,phase:.observing)
                p.journal = .record(r)
                if late { p.beforeFinalRead=change } else { change(p) }
                XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:r.id),.denied)
                XCTAssertEqual(p.journal,.record(r))
                XCTAssertTrue(p.writes.isEmpty)
            }
        }
    }
    func testAutoIgnoresOtherSessionKinds() {
        for phase in [SessionReceipt.Phase.pending,.active,.external,.restoring,.observing] {
            let p = SafetyPort(); p.percent = 50
            let r = SessionReceipt(id:UUID(),target:phase == .observing ? 55:50,started:p.time,phase:phase)
            p.journal = .record(r)
            XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:r.id),.denied)
            XCTAssertTrue(p.writes.isEmpty)
        }
    }
}

extension SessionSafetyTests {
    func testAllManagedLimitsRemainRegisteredAcrossDaysAndRestore() {
        for n in targets {
            let p=SafetyPort()
            let e=SessionEngine(port:p)
            XCTAssertEqual(e.startLongObservation(target:n, descending:true),.waiting)
            p.registration = .limit(n)
            p.advance()
            XCTAssertEqual(e.tick(),.observing)
            guard case .record(let receipt)=p.journal else { return XCTFail() }
            XCTAssertEqual(receipt.target,n)
            XCTAssertEqual(SessionInterruption.decide(command:nil,journal:p.journal),.observe)
            p.percent=n
            for delta in [4201.0,14401,259200] {
                p.advance(delta)
                XCTAssertEqual(e.tick(),.observing)
                XCTAssertEqual(p.writes,[[80,n]])
            }
            let restore=SessionEngine(port:p)
            XCTAssertEqual(restore.recover(),.restoring)
            p.registration = .limit(80)
            p.advance()
            XCTAssertEqual(restore.tick(),.restored)
            XCTAssertEqual(p.writes,[[80,n],[n,80]])
            XCTAssertEqual(p.journal,.absent)
        }
    }

    func testManagedReconnectUsesReceiptTargetWithoutForcedDescent() {
        for n in targets {
            let p=SafetyPort()
            let r=SessionReceipt(id:UUID(),target:n,started:p.time,phase:.observing)
            p.journal = .record(r)
            p.percent=n+1
            XCTAssertEqual(SessionEngine(port:p).resumeObservation(authorizedID:r.id,target:n),.denied)
            p.percent=n-1
            XCTAssertEqual(SessionEngine(port:p).resumeObservation(authorizedID:r.id,target:n == 50 ? 55 : 50),.denied)
            XCTAssertEqual(SessionEngine(port:p).resumeObservation(authorizedID:UUID(),target:n),.denied)
            XCTAssertTrue(p.writes.isEmpty)
            let e=SessionEngine(port:p)
            XCTAssertEqual(e.resumeObservation(authorizedID:r.id,target:n),.waiting)
            p.registration = .limit(n)
            XCTAssertEqual(e.tick(),.observing)
            XCTAssertEqual(p.writes,[[80,n]])
        }
    }

    func testSafetyRestoreUsesVerifiedOwnershipAndFreshReadings() {
        for n in targets {
            for charging in [true,false] {
                let p=SafetyPort()
                p.percent=charging ? n+3 : n-10
                p.charging=charging
                p.current=charging ? 100 : 0
                p.value=n
                p.registration = .limit(n)
                p.journal = .record(SessionReceipt(id:UUID(),target:n,started:p.time,phase:.observing))
                var watch=ObservationWatch()
                let id=UUID()
                for t in stride(from:0.0,through:300,by:30) {
                    let w=watch.evaluate(id:id,uptime:t,heat:.normal,row:p.read().sample,manual:n,
                        registration:p.registration,override:.notObserved,target:n)
                    XCTAssertEqual(watch.recoveryDue,t >= 300)
                    XCTAssertEqual(w,t < 300 ? [] : (charging ? [.limit] : [.undercharge]))
                }
                let engine=SessionEngine(port:p)
                XCTAssertEqual(engine.recoverIfUnsafe(target:n),.restoring)
                XCTAssertEqual(p.writes,[[n,80]])
                p.registration = .limit(80)
                XCTAssertEqual(engine.tick(),.restored)
            }
            let faults:[(SafetyPort)->Void]=[
                { $0.temperature=40 },{ $0.normal=false },{ $0.connected=false },{ $0.full = .requested },
                { $0.registration = .limit(95) },{ $0.value=100 },{ $0.age=4000 },{ $0.percent=n },
                { $0.afterRestoreIntent={ $0.temperature=45 } }
            ]
            for fault in faults {
                let p=SafetyPort()
                p.percent=n-10
                p.value=n
                p.registration = .limit(n)
                p.journal = .record(SessionReceipt(id:UUID(),target:n,started:p.time,phase:.observing))
                fault(p)
                _=SessionEngine(port:p).recoverIfUnsafe(target:n)
                XCTAssertTrue(p.writes.isEmpty)
            }
        }
    }
}

extension SessionSafetyTests {
    func testChangingManagedTargetReturnsThroughVerifiedBaseline() {
        for from in targets {
            for to in targets where from != to {
                let p=SafetyPort()
                p.percent=from
                p.value=from
                p.registration = .limit(from)
                p.journal = .record(SessionReceipt(id:UUID(),target:from,started:p.time,phase:.observing))
                let restore=SessionEngine(port:p)
                XCTAssertEqual(restore.recover(),.restoring)
                XCTAssertEqual(SessionEngine(port:p).startLongObservation(target:to,descending:from>to),.denied)
                p.registration = .limit(80)
                XCTAssertEqual(restore.tick(),.restored)
                let next=SessionEngine(port:p)
                XCTAssertEqual(next.startLongObservation(target:to,descending:from>to),.waiting)
                p.registration = .limit(to)
                XCTAssertEqual(next.tick(),.observing)
                XCTAssertEqual(p.writes,[[from,80],[80,to]])
            }
        }
    }
    func testSafetyDoesNotAccumulateMixedFaultsOrSleepingTime() {
        let p=SafetyPort(), id=UUID()
        var watch=ObservationWatch()
        p.percent=70
        func inspect(_ t:Double) -> Bool {
            _=watch.evaluate(id:id,uptime:t,heat:.normal,row:p.read().sample,manual:60,
                registration:p.registration,override:.notObserved,target:60)
            return watch.recoveryDue
        }
        p.charging=true; p.current=200
        for t in stride(from:0.0,through:300,by:30) { XCTAssertFalse(inspect(t)) }
        p.registration = .limit(60)
        for t in stride(from:330.0,through:600,by:30) { XCTAssertFalse(inspect(t)) }
        watch.interrupt()
        for t in stride(from:700.0,through:970,by:30) { XCTAssertFalse(inspect(t)) }
        p.charging=false; p.current=0; p.percent=48
        for t in stride(from:1000.0,through:1270,by:30) { XCTAssertFalse(inspect(t)) }
        XCTAssertTrue(inspect(1300))
        p.connected=false
        XCTAssertFalse(inspect(1330))
    }
}

final class ProtectedRecoveryTests:XCTestCase {
    let targets=[50,55,60,65,70,75]
    private func scope()->RecoveryScope {
        RecoveryScope(build:"26C62",firmware:"mBoot-20457.61.4",user:501,bootID:UUID())
    }
    private func session(_ target:Int=50)->(SafetyPort,SessionReceipt) {
        let p=SafetyPort()
        p.percent=target; p.value=target; p.registration = .limit(target)
        var r=SessionReceipt(id:UUID(),target:target,started:p.time,phase:.observing)
        r.protection=scope()
        p.journal = .record(r)
        return (p,r)
    }
    private func step(_ p:SafetyPort,_ r:SessionReceipt)->SessionResult {
        OrphanRecovery.step(p,expectedID:r.id) { $0 == r.protection }
    }
    func testDelayedServiceRemindedOnceWithoutRewritingPreference() {
        for n in targets {
            let p = SafetyPort(), e = SessionEngine(port:p,scope:scope())
            XCTAssertEqual(e.startLongObservation(target:n,descending:true),.waiting)
            for seconds in [2,4,8,10,20,30,60,90,120,150,168] {
                p.advance(Double(seconds) - (p.uptime - 36000))
                XCTAssertEqual(e.tick(),.waiting)
                XCTAssertEqual(p.notifications, seconds < 8 ? [] : [n])
            }
            p.registration = .limit(n)
            p.advance(1)
            XCTAssertEqual(e.tick(),.observing)
            XCTAssertEqual(p.writes,[[80,n]])
        }
    }

    func testNoReminderForChangedOrUnconfirmedPolicy() {
        for reg in [PowerRegistration.limit(50), .limit(60), .unknown, .none, .ambiguous, .limit(80)] {
            let p = SafetyPort(), e = SessionEngine(port:p,scope:scope())
            XCTAssertEqual(e.startLongObservation(target:50,descending:true),.waiting)
            p.registration = reg
            p.advance()
            e.tick(stop:reg == .limit(80))
            XCTAssertTrue(p.notifications.isEmpty)
        }
    }

    func testExitAfterRegistrationAndDelayedReadback() {
        for n in targets {
            let p=SafetyPort(), tag=scope()
            let e=SessionEngine(port:p,scope:tag)
            XCTAssertEqual(e.startLongObservation(target:n,descending:true),.waiting)
            p.registration = .limit(n);p.advance()
            XCTAssertEqual(e.tick(),.observing)
            guard case .record(let r)=p.journal else { return XCTFail() }
            XCTAssertEqual(r.protection,tag)
            XCTAssertEqual(step(p,r),.restoring)
            XCTAssertEqual(step(p,r),.restoring)
            XCTAssertEqual(p.writes,[[80,n],[n,80]])
            p.registration = .limit(80)
            XCTAssertEqual(step(p,r),.restored)
            XCTAssertEqual(p.journal,.absent)
            XCTAssertEqual(step(p,r),.denied)
        }
    }
    func testDurableWriteIntentAcrossRestart() {
        for n in targets {
            for fault in [SafetyPort.Fault.ambiguousBeforeSave,.ambiguousAfterSave,.delayedSave] {
                let (p,r)=session(n)
                p.changeFault=fault
                for _ in 0..<5 { XCTAssertEqual(step(p,r),.restoring) }
                XCTAssertEqual(p.writes,[[n,80]])
                guard case .record(let current)=p.journal else { return XCTFail() }
                XCTAssertEqual(current.recoveryIssued,true)
            }
        }
    }
    func testBoundedRetryOnlyAfterKnownRefusal() {
        let (p,r)=session()
        for _ in 0..<7 { p.changeFault = .refused; XCTAssertEqual(step(p,r),.restoring) }
        XCTAssertEqual(p.writes,[[50,80],[50,80]])
    }
    func testRestartDoesNotResetRecoveryBudget() {
        for expired in [true,false] {
            let (p,r)=session()
            let now=Date()
            for _ in 0..<(expired ? 1:5) {
                XCTAssertEqual(OrphanRecovery.step(p,expectedID:r.id,now:now){ _ in false },.restoring)
            }
            let later=now.addingTimeInterval(expired ? 301:1)
            XCTAssertEqual(OrphanRecovery.step(p,expectedID:r.id,now:later){ _ in true },.restoring)
            XCTAssertTrue(p.writes.isEmpty)
            p.value=80; p.registration = .limit(80)
            XCTAssertEqual(OrphanRecovery.step(p,expectedID:r.id,now:later){ _ in true },.restored)
        }
    }
    func testNeverReplayAfterRebootOrChangeOfOwner() {
        let (p,r)=session()
        p.value=80; p.registration = .limit(80)
        let guardInfo=r.protection!
        XCTAssertFalse(guardInfo.sameBoot(UUID()))
        XCTAssertFalse(guardInfo.permits(build:"26D99",firmware:guardInfo.firmware,user:501))
        XCTAssertFalse(guardInfo.permits(build:guardInfo.build,firmware:nil,user:501))
        XCTAssertFalse(guardInfo.permits(build:guardInfo.build,firmware:"new",user:501))
        XCTAssertFalse(guardInfo.permits(build:guardInfo.build,firmware:guardInfo.firmware,user:502))
        XCTAssertTrue(guardInfo.permits(build:guardInfo.build,firmware:guardInfo.firmware,user:501))
        XCTAssertEqual(SessionEngine(port:p,scope:guardInfo).resumeObservation(authorizedID:r.id,target:r.target),.denied)
        XCTAssertEqual(SessionEngine(port:p).resume50(authorizedID:r.id),.denied)
        XCTAssertEqual(step(p,r),.restored)
        XCTAssertTrue(p.writes.isEmpty)
    }
    func testUnauthenticatedAndChangedOwnerCannotWrite() {
        let (p,r)=session()
        XCTAssertEqual(OrphanRecovery.step(p,expectedID:UUID()){_ in true},.denied)
        XCTAssertEqual(OrphanRecovery.step(p,expectedID:r.id){_ in false},.restoring)
        XCTAssertTrue(p.writes.isEmpty)
        var legacy=r;legacy.protection=nil
        p.journal = .record(legacy)
        XCTAssertEqual(OrphanRecovery.step(p,expectedID:r.id){_ in true},.denied)
        XCTAssertTrue(p.writes.isEmpty)
        XCTAssertEqual(p.journal,.record(legacy))
    }
    func testForeignPolicyStickyEvenAfterReturningToTarget() {
        for n in targets {
            for reg in [PowerRegistration.limit(90),.ambiguous] {
                let (p,r)=session(n); p.registration=reg
                XCTAssertEqual(step(p,r),.external)
                p.registration = .limit(n)
                XCTAssertEqual(step(p,r),.denied)
                XCTAssertTrue(p.writes.isEmpty)
            }
        }
    }
    func testStaleOrUnsafeReadBlocksBothChecks() {
        let changes:[(SafetyPort)->Void]=[
            {$0.value=nil},{$0.value=80},{$0.registration = .none},{$0.registration = .unknown},
            {$0.registration = .limit(80)},{$0.temperature=40},{$0.normal=false},{$0.connected=false},
            {$0.onAC=false},{$0.available=false},{$0.age=600},{$0.hasSample=false},
            {$0.full = .requested},{$0.full = .unknown},{$0.percent=10}
        ]
        for change in changes {
            for second in [false,true] {
                let (p,r)=session()
                if second { p.beforeFinalRead=change } else { change(p) }
                XCTAssertEqual(step(p,r),.restoring)
                XCTAssertTrue(p.writes.isEmpty)
                XCTAssertNotEqual(p.journal,.absent)
            }
        }
    }
    func testDiskFailureAndExternalRace() {
        for i in [1,2] {
            let (p,r)=session();p.failReplacement=i
            XCTAssertEqual(step(p,r),.uncertain);XCTAssertTrue(p.writes.isEmpty)
        }
        let (p,r)=session()
        p.beforeFinalRead={$0.value=90}
        XCTAssertEqual(step(p,r),.external);XCTAssertTrue(p.writes.isEmpty)
    }
    func testLegacyAndProtectedRecordsPersistAndCannotSwapScope() throws {
        let dir=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let db=try SessionJournal(directory:dir.path,owner:geteuid())
        let (_,r)=session()
        try db.replace(nil,with:r)
        XCTAssertEqual(db.load(),.record(r))
        var old=r;old.protection=nil
        XCTAssertThrowsError(try db.replace(r,with:old))
        try db.replace(r,with:nil)
        try db.replace(nil,with:old)
        XCTAssertEqual(db.load(),.record(old))
    }
}
