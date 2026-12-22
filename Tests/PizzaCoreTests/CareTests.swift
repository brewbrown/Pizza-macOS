// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class CareTests: XCTestCase, @unchecked Sendable {
    let time = Date(timeIntervalSince1970: 1700000000)
    func row(_ percent:Int, _ seconds:Double = 0, ac:Bool = true, external:Bool? = true,
             full:Bool? = false, charging:Bool = false, registryAge:Double? = 0,
             milliamps:Int? = 0, rawCurrent:Int? = 3000, rawMax:Int? = 5000) -> Sample {
        let date = time.addingTimeInterval(seconds)
        return Sample(date:date, percent:percent,onAC:ac,charging:charging,temperatureC:nil,cycles:nil,
            millivolts:nil,milliamps:milliamps,externalConnected:external,rawCurrent:rawCurrent,rawMax:rawMax,
            registryUpdatedAt:registryAge.map { date.addingTimeInterval(-$0) },temperatureSource:nil,fullyCharged:full)
    }
    func testLongObservationLowBatteryWarningRequiresVerifiedCharging() {
        let now = Date()
        func sample(_ percent: Int, _ charging: Bool, _ current: Int?) -> Sample {
            Sample(date: now, percent: percent, onAC: true, charging: charging, temperatureC: 32,
                   cycles: nil, millivolts: nil, milliamps: current, externalConnected: true,
                   rawCurrent: nil, rawMax: nil, registryUpdatedAt: now, temperatureSource: nil)
        }
        XCTAssertFalse(Care.needsLongObservationLowBatteryAlert(sample(31, false, 0)))
        XCTAssertTrue(Care.needsLongObservationLowBatteryAlert(sample(30, false, 0)))
        XCTAssertTrue(Care.needsLongObservationLowBatteryAlert(sample(29, false, -200)))
        XCTAssertTrue(Care.needsLongObservationLowBatteryAlert(sample(30, true, nil)))
        XCTAssertFalse(Care.needsLongObservationLowBatteryAlert(sample(30, true, 200)))
    }

    func testThermalCooldown() {
        var g = HeatGuard()
        g.update(.fair,uptime:10); XCTAssertFalse(g.blocked)
        g.update(.serious,uptime:20); XCTAssertTrue(g.blocked)
        g.update(.critical,uptime:50); XCTAssertEqual(g.state,.critical)
        g.update(.nominal,uptime:349); XCTAssertEqual(g.state,.cooling)
        g.update(.nominal,uptime:350); XCTAssertFalse(g.blocked)
        g.update(.nominal,uptime:.nan); XCTAssertTrue(g.blocked)
    }
    func testCompletionRequiresIndependentSignals() {
        func result(_ s:Sample?, at:Double=0, conflict:Bool=false, heat:HeatGuard.State = .normal) -> Care.End? {
            Care.endReason(sample:s,now:time.addingTimeInterval(at),deadline:time.addingTimeInterval(600),heat:heat,conflict:conflict)
        }
        XCTAssertNil(result(row(99,full:true)))
        XCTAssertNil(result(row(100,full:nil)))
        XCTAssertNil(result(row(100,full:true,charging:true)))
        XCTAssertNil(result(row(100,full:true),at:181))
        XCTAssertNil(result(row(100,full:true),conflict:true))
        XCTAssertEqual(result(row(100,full:true)),.full)
        XCTAssertNil(result(row(83,ac:false,external:true)))
        XCTAssertNil(result(row(83,ac:false,external:nil)))
        XCTAssertEqual(result(row(83,ac:false,external:false)),.disconnected)
        XCTAssertEqual(result(nil,at:601),.expired)
        XCTAssertEqual(result(nil,heat:.serious),.heat)
    }
    func testNoLowTrialAboveTargetOrWithoutPower() {
        for level in 0...100 {
            let reason = Care.trialBlock(sample:row(level),now:time,capable:true,manual:80,heat:false,conflict:false,hasReceipt:false)
            XCTAssertEqual(reason == nil,(20...60).contains(level))
        }
        for s in [row(60,ac:false),row(60,external:nil),row(60,-181)] {
            XCTAssertNotNil(Care.trialBlock(sample:s,now:time,capable:true,manual:80,heat:false,conflict:false,hasReceipt:false))
        }
        XCTAssertNotNil(Care.trialBlock(sample:row(60),now:time,capable:true,manual:85,heat:false,conflict:false,hasReceipt:false))
        XCTAssertNotNil(Care.trialBlock(sample:row(60),now:time,capable:true,manual:80,heat:true,conflict:false,hasReceipt:false))
    }
    func testLiveTrialNoUnverifiedPass() {
        var t = HoldSession()
        t.accept(row(80))
        XCTAssertFalse(t.started)
        for i in 0...70 { t.accept(row(60,Double(i)*60)); t.accept(row(60,Double(i)*60)) }
        XCTAssertTrue(t.finished)
        XCTAssertEqual(t.rows.count,71)
        XCTAssertEqual(t.assessment.coverage,1)
        XCTAssertEqual(t.assessment.status,.inconclusive)
    }
    func testSameUpdateRetainsMissingSignalsAndRecovery() {
        for missing in [
            row(60,600.25,external:nil,registryAge:0.25),
            row(60,600.25,registryAge:0.25,milliamps:nil),
            row(60,600.25,registryAge:0.25,rawCurrent:nil),
            row(60,600.25,registryAge:0.25,rawMax:nil)
        ] {
            var t = HoldSession()
            t.accept(row(60))
            t.accept(row(60,600))
            t.accept(row(60,600.125,registryAge:0.125)) // Unchanged poll.
            t.accept(missing)
            t.accept(row(60,600.5,registryAge:0.5))
            t.accept(row(60,660))
            t.accept(row(60,720))
            XCTAssertEqual(t.rows.count,6)
            XCTAssertEqual(t.rows[2].date,missing.date)
            XCTAssertEqual(t.assessment.validSeconds,60)
        }
    }
    func testNoStartWithoutFreshConnectedPower() {
        var t = HoldSession()
        t.accept(row(60,external:nil))
        t.accept(row(60,1,external:false))
        t.accept(row(60,2,registryAge:nil))
        t.accept(row(60,3,registryAge:181))
        XCTAssertFalse(t.started)
        t.accept(row(60,4))
        XCTAssertTrue(t.started)
    }
    func testFreshnessExpiryAndIOPSExcursionsRemainVisible() {
        var t = HoldSession()
        t.accept(row(60))
        t.accept(row(60,780,registryAge:180))
        t.accept(row(60,780.25,registryAge:180.25))
        XCTAssertEqual(t.rows.count,3)
        XCTAssertTrue(t.assessment.reasons.contains("missingOrStaleUpdate"))
        t.accept(row(60,780.5,ac:false,registryAge:180.5))
        t.accept(row(63,780.75,registryAge:nil))
        t.accept(row(60,781))
        XCTAssertEqual(t.assessment.status,.failed)
        XCTAssertTrue(t.assessment.reasons.contains("batteryPowerObserved"))
        XCTAssertTrue(t.assessment.reasons.contains("outside58to62"))
    }
    func testRepeatedReadingsAtScoringBoundaries() {
        var t = HoldSession()
        t.accept(row(60))
        t.accept(row(60,599,ac:false))
        t.accept(row(60,600,ac:false,registryAge:1))
        XCTAssertTrue(t.assessment.reasons.contains("batteryPowerObserved"))
        t.accept(row(60,4199))
        t.accept(row(60,4200,registryAge:1))
        XCTAssertTrue(t.finished)
        XCTAssertEqual(t.elapsed,4200)
    }
    func testInterruptedSessionNeverResumes() {
        var t = HoldSession()
        t.accept(row(60)); t.interrupt(); t.accept(row(60,4200))
        XCTAssertTrue(t.interrupted)
        XCTAssertEqual(t.rows.count,1)
        XCTAssertEqual(t.assessment.status,.inconclusive)
    }
    func testPatternNeedsSufficientDays() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let h = BatteryHistory(url:url.appendingPathComponent("index"))
        var snap = HistorySnapshot.empty
        for day in 0...2 {
            for i in 0...100 {
                let r = row(80,Double(day*86400+i*150))
                snap = try await h.record(r,now:r.date)
            }
            if day < 2 { XCTAssertEqual(Care.pattern(snap.days),.learning) }
        }
        XCTAssertEqual(Care.pattern(snap.days),.plugged(100))
    }
    func testTargetAndDescentAreMutuallyExclusive() {
        XCTAssertEqual(Care.trialTargets,[40,45,50,55,60,65,70,75])
        XCTAssertEqual(LimitCatalog.trialLevels,[50,55,60,65,70,75])
        for target in Care.trialTargets {
            for n in -1...101 {
                for lower in [false,true] {
                    let block = Care.trialBlock(sample:row(n), now:time, capable:true, manual:80,
                        heat:false, conflict:false, hasReceipt:false, target:target, allowDescent:lower)
                    let correctSide = lower ? (n > target && n <= 100) : (20...target).contains(n)
                    XCTAssertEqual(block == nil, target >= 50 && correctSide)
                }
            }
        }
    }
    func testDescentDoesNotBypassGuards() {
        for s in [row(80,ac:false),row(80,external:nil),row(80,external:false),row(80,-181),row(80,registryAge:181)] {
            XCTAssertNotNil(Care.trialBlock(sample:s,now:time,capable:true,manual:80,
                heat:false,conflict:false,hasReceipt:false,target:50,allowDescent:true))
        }
        for manual in [40,45,60,75,85,100] {
            let result = Care.trialBlock(sample:row(80),now:time,capable:true,manual:manual,
                heat:false,conflict:false,hasReceipt:false,target:50,allowDescent:true)
            XCTAssertNotNil(result)
            if manual < 80 { XCTAssertTrue(result?.contains("\(manual)%") == true) }
        }
        for n in 0...3 {
            XCTAssertNotNil(Care.trialBlock(sample:row(80),now:time,capable:n != 0,manual:80,
                heat:n == 1,conflict:n == 2,hasReceipt:n == 3,target:50,allowDescent:true))
        }
    }
    func testObservationRangeIsAlwaysTwoPointsEitherSide() {
        for target in Care.trialTargets {
            for offset in [-2,2] {
                var session = HoldSession(target:target)
                XCTAssertEqual(session.target,target)
                session.accept(row(target-3))
                session.accept(row(target+3))
                XCTAssertFalse(session.started)
                session.accept(row(target+offset))
                XCTAssertTrue(session.started)
                for minute in 1...70 { session.accept(row(target+offset,Double(minute)*60)) }
                XCTAssertEqual(session.assessment.coverage,1)
                XCTAssertEqual(session.assessment.target,target)
                XCTAssertEqual(session.assessment.status,.inconclusive)
            }
        }
    }
    func testInvalidTargetCannotArm() {
        for target in [Int.min,39,42,61,76,80,Int.max] {
            var session = HoldSession(target:target)
            session.accept(row(60))
            XCTAssertFalse(session.started)
            XCTAssertNotNil(Care.trialBlock(sample:row(40),now:time,capable:true,manual:80,
                heat:false,conflict:false,hasReceipt:false,target:target))
        }
    }
}

extension CareTests {
    private func receipt(_ phase: SessionReceipt.Phase, _ target: Int = 50) -> JournalView {
        .record(SessionReceipt(id: UUID(), target: target, started: time, phase: phase))
    }

    func testSleepNeverStopsLongObservationEvenDuringHandoff() {
        let persisted = receipt(.observing)
        for command: SessionCommand? in [nil, .observe50] {
            XCTAssertEqual(SessionInterruption.decide(command: command, journal: persisted), .observe)
        }
    }

    func testSleepStillStopsLiveTrialsAndPendingAuthorization() {
        for command: SessionCommand in [.verify75, .trial(50, descent: true),
                                        .trial(60, descent: false), .observe50] {
            for journal: JournalView in [.absent, .invalid, receipt(.pending), receipt(.active)] {
                XCTAssertEqual(SessionInterruption.decide(command: command, journal: journal), .interrupt)
            }
        }
        for phase: SessionReceipt.Phase in [.pending, .active] {
            XCTAssertEqual(SessionInterruption.decide(command: nil, journal: receipt(phase)), .interrupt)
        }
        XCTAssertEqual(SessionInterruption.decide(command: .trial(50, descent: true),
                                                  journal: receipt(.observing)), .interrupt)
    }

    func testSleepDoesNotSendStopForPassiveJournalOrRecovery() {
        for journal: JournalView in [.absent, .invalid, receipt(.restoring), receipt(.external)] {
            XCTAssertEqual(SessionInterruption.decide(command: nil, journal: journal), .idle)
        }
    }

    func testWakeRequiresNewBatteryTimestampAndRejectsUnknownData() {
        var gate = WakeSampleGate()
        XCTAssertFalse(gate.waiting)
        gate.begin(at: time)
        XCTAssertTrue(gate.waiting)
        XCTAssertFalse(gate.accepts(nil))
        XCTAssertFalse(gate.accepts(row(50, -1)))
        XCTAssertFalse(gate.accepts(row(50, 2, registryAge: 10)))
        XCTAssertFalse(gate.accepts(row(50, 3, registryAge: nil)))
        XCTAssertFalse(gate.accepts(row(50, 4, registryAge: -1)))
        XCTAssertFalse(gate.accepts(row(50, 300, registryAge: 200)))
        XCTAssertTrue(gate.accepts(row(80, 60, registryAge: 1)))
        gate.reset()
        XCTAssertFalse(gate.waiting)
        XCTAssertFalse(gate.accepts(row(80, 62)))
    }

    func testSecondWakeDoesNotReuseFirstWakesSample() {
        var gate = WakeSampleGate()
        gate.begin(at: time)
        XCTAssertTrue(gate.accepts(row(50, 1)))
        gate.begin(at: time.addingTimeInterval(90))
        XCTAssertFalse(gate.accepts(row(50, 92, registryAge: 5)))
        XCTAssertTrue(gate.accepts(row(50, 98)))
    }
}
