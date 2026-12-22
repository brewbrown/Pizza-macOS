// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class HoldAssessmentTests: XCTestCase {
    private func row(_ minute: Int, offset: Int = 0, updateOffset: Int? = 0, percent: Int = 60,
                     ac: Bool = true, connected: Bool? = true, current: Int? = 0,
                     raw: Int? = 3000, charging: Bool = false, maximum: Int = 5000,
                     source: String? = "AppleSmartBattery") -> Sample {
        let date = Date(timeIntervalSince1970: Double(1_700_000_000 + minute * 60 + offset))
        return Sample(date: date, percent: percent, onAC: ac, charging: charging,
                      temperatureC: nil, cycles: nil, millivolts: nil, milliamps: current,
                      externalConnected: connected, rawCurrent: raw, rawMax: maximum,
                      registryUpdatedAt: updateOffset.map { date.addingTimeInterval(Double($0)) },
                      temperatureSource: nil, rawCapacitySource: source)
    }

    private var full: [Sample] { (0...70).map { row($0) } }

    func testWarmupAndOneHourOnly() throws {
        var data = full
        data[9] = row(9, percent: 55)
        data.append(row(71, percent: 90))
        let result = HoldAssessment.evaluate(data, adapterSwitching: false)
        XCTAssertEqual(result.status, .consistent)
        XCTAssertEqual(result.uniqueUpdates, 61)
        XCTAssertEqual(result.validSeconds, 3600)
        XCTAssertEqual(result.coverage, 1)
        let copy = try JSONDecoder().decode(HoldAssessment.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(copy.status, result.status)
    }

    func testSwitchingCannotBeInferredFromAZeroCurrent() {
        XCTAssertEqual(HoldAssessment.evaluate(full).status, .inconclusive)
        XCTAssertEqual(HoldAssessment.evaluate(full, adapterSwitching: true).status, .failed)
        XCTAssertEqual(HoldAssessment.evaluate([], adapterSwitching: false).status, .inconclusive)
    }

    func testAbortedAndUnorderedCapture() {
        var rows = full
        rows.removeLast()
        // 59 minutes of valid observations alone do not complete the trial.
        let partial = HoldAssessment.evaluate(rows, adapterSwitching: false)
        XCTAssertGreaterThan(partial.coverage, 0.95)
        XCTAssertEqual(partial.status, .inconclusive)
        rows.swapAt(20, 21)
        XCTAssertEqual(HoldAssessment.evaluate(rows, adapterSwitching: false).status, .inconclusive)
    }

    func testClockAndDataGaps() {
        let missingMinutes = (0...70).filter { !(18...20).contains($0) }.map { row($0) }
        let result = HoldAssessment.evaluate(missingMinutes, adapterSwitching: false)
        XCTAssertEqual(result.status, .inconclusive)
        XCTAssertEqual(result.validSeconds, 3360)
        let exactly95 = (0...70).map { row($0, updateOffset: $0 < 13 ? nil : 0) }
        XCTAssertEqual(HoldAssessment.evaluate(exactly95, adapterSwitching: false).status, .consistent)
        for invalid: Int? in [nil, 1, -181] {
            let trace = (0...70).map { row($0, updateOffset: invalid) }
            XCTAssertEqual(HoldAssessment.evaluate(trace, adapterSwitching: false).coverage, 0)
        }
    }

    func testRepeatedPollingDoesNotIncreaseEvidence() {
        var repeated = full
        for m in (10..<70).reversed() {
            repeated.insert(row(m, offset: 30, updateOffset: -30), at: m + 1)
        }
        let normal = HoldAssessment.evaluate(repeated, adapterSwitching: false)
        XCTAssertEqual(normal.uniqueUpdates, 61)
        XCTAssertEqual(normal.validSeconds, 3600)
        let fourMinuteSteps = (0...70).map { row($0, updateOffset: -(($0 % 4) * 60)) }
        XCTAssertEqual(HoldAssessment.evaluate(fourMinuteSteps, adapterSwitching: false).coverage, 0)
    }

    func testFailureCannotBeAveragedAway() {
        for invalid in [row(32, percent: 57), row(32, percent: 63), row(32, ac: false)] {
            var rows = full
            rows[32] = invalid
            XCTAssertEqual(HoldAssessment.evaluate(rows, adapterSwitching: false).status, .failed)
        }
        for boundary in [58, 62] {
            let rows = (0...70).map { row($0, percent: boundary) }
            XCTAssertEqual(HoldAssessment.evaluate(rows, adapterSwitching: false).status, .consistent)
        }
    }

    func testContradictoryAndUncalibratedSignals() {
        for current: Int? in [1, -1, nil] {
            let data = (0...70).map { row($0, current: current) }
            XCTAssertEqual(HoldAssessment.evaluate(data, adapterSwitching: false).status, .inconclusive)
        }
        for trace in [(0...70).map { row($0, connected: nil) },
                      (0...70).map { row($0, connected: false) },
                      (0...70).map { row($0, raw: nil) },
                      (0...70).map { row($0, charging: true) }] {
            XCTAssertEqual(HoldAssessment.evaluate(trace, adapterSwitching: false).coverage, 0)
        }
    }

    func testAlternatingRawCapacityRejectsApparentHold() {
        var rows = full
        for i in [15, 17] { rows[i] = row(i, raw: 2950) }
        let result = HoldAssessment.evaluate(rows, adapterSwitching: false)
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.reasons.contains("repeatedCapacityReversals"))
    }

    func testIOPSExcursionSurvivesMissingStaleOrReversedRegistryTime() {
        for offset: Int? in [nil, -181, -90, 1] {
            for bad in [row(32, updateOffset: offset, ac: false), row(32, updateOffset: offset, percent: 63)] {
                var trace = full
                trace[32] = bad
                let result = HoldAssessment.evaluate(trace, adapterSwitching: false)
                XCTAssertGreaterThan(result.coverage, 0.95)
                XCTAssertEqual(result.status, .failed)
                XCTAssertTrue(result.reasons.contains(bad.onAC ? "outside58to62" : "batteryPowerObserved"))
            }
        }
    }

    func testAccumulatingIdleDriftCannotPassAsConstantCapacity() {
        for delta in [10, -10] {
            let trace = (0...70).map { row($0, raw: 3000 + ($0 - 10) * delta) }
            let result = HoldAssessment.evaluate(trace, adapterSwitching: false)
            XCTAssertEqual(result.status, .inconclusive)
            XCTAssertTrue(result.reasons.contains("cumulativeCapacityDrift"))
            XCTAssertEqual(result.validSeconds, 120)
        }
        let noise = (0...70).map { row($0, raw: 3000 + $0 % 15, maximum: 5000 + $0) }
        XCTAssertEqual(HoldAssessment.evaluate(noise, adapterSwitching: false).status, .consistent)
    }

    func testSourceSwitchDoesNotCreateEvidenceOfACycle() {
        let mixed = (0...70).map { minute in
            minute.isMultiple(of: 2) ? row(minute) : row(minute, raw: 2900, source: "AppleSmartBatteryPack.BatteryData")
        }
        let result = HoldAssessment.evaluate(mixed, adapterSwitching: false)
        XCTAssertEqual(result.coverage, 0)
        XCTAssertEqual(result.status, .inconclusive)
        XCTAssertTrue(result.reasons.contains("capacitySourceChanged"))
        XCTAssertFalse(result.reasons.contains("repeatedCapacityReversals"))
        let legacy = (0...70).map { row($0, source: nil) }
        XCTAssertEqual(HoldAssessment.evaluate(legacy, adapterSwitching: false).coverage, 1)
    }

    func testDuplicateWithConflictingMaximumIsExcluded() {
        var trace = full
        trace.insert(row(32, offset: 30, updateOffset: -30, maximum: 4900), at: 33)
        let result = HoldAssessment.evaluate(trace, adapterSwitching: false)
        XCTAssertTrue(result.reasons.contains("contradictoryDuplicate"))
        XCTAssertEqual(result.validSeconds, 3540)
    }
    func testEveryTargetUsesItsOwnStrictBand() {
        for target in Care.trialTargets {
            var trace = (0...70).map { row($0,percent:target) }
            let report = HoldAssessment.evaluate(trace,adapterSwitching:false,target:target)
            XCTAssertEqual(report.status,.consistent)
            XCTAssertEqual(report.target,target)
            XCTAssertTrue(report.summary.contains("\(target)%"))
            for bad in [target-3,target+3] {
                trace[11] = row(11,updateOffset:nil,percent:bad)
                let invalid = HoldAssessment.evaluate(trace,adapterSwitching:false,target:target)
                XCTAssertEqual(invalid.status,.failed)
                XCTAssertTrue(invalid.reasons.contains("outside\(target-2)to\(target+2)"))
            }
        }
    }
    func testInvalidObservationTargetIsInconclusive() {
        for target in [Int.min,39,62,76,100,Int.max] {
            let report = HoldAssessment.evaluate(full,adapterSwitching:false,target:target)
            XCTAssertEqual(report.status,.inconclusive)
            XCTAssertEqual(report.coverage,0)
            XCTAssertTrue(report.reasons.contains("invalidTarget"))
        }
    }
    func testLegacyReportDefaultsToSixtyAndNewReportCarriesTarget() throws {
        let report = HoldAssessment.evaluate(full,target:45)
        let data = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(HoldAssessment.self,from:data).target,45)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        raw.removeValue(forKey:"target")
        let old = try JSONSerialization.data(withJSONObject:raw)
        XCTAssertEqual(try JSONDecoder().decode(HoldAssessment.self,from:old).target,60)
    }
}
