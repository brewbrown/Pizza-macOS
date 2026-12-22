// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class TrialFileTests: XCTestCase {
    private func sample(_ t:Double, ac:Bool=true) -> Sample {
        Sample(date:Date(timeIntervalSinceReferenceDate:t),percent:60,onAC:ac,charging:false,
               temperatureC:nil,cycles:nil,millivolts:nil,milliamps:0,externalConnected:ac,
               rawCurrent:3000,rawMax:5000,registryUpdatedAt:Date(timeIntervalSinceReferenceDate:floor(t)),temperatureSource:nil)
    }
    func testRetainsSubsecondACTransitions() throws {
        let rows = [sample(812300000.1),sample(812300000.12501,ac:false),sample(812300000.12502)]
        let result = try TrialFile.decode(TrialFile.encode(rows))
        XCTAssertEqual(result.map(\.date),rows.map(\.date))
        XCTAssertEqual(result.map(\.onAC),[true,false,true])
    }
    func testLegacyTimestampAndTampering() throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let date = sample(820000000)
        let old = try e.encode(date)
        XCTAssertEqual(try TrialFile.decode(old).first?.date,date.date)
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with:old) as? [String:Any])
        row["observedReferenceSeconds"] = 820000003.0
        XCTAssertThrowsError(try TrialFile.decode(JSONSerialization.data(withJSONObject:row)))
    }
    func testBackoffNeverRunsOnFreshStartAndIsBounded() {
        var b = ReadBackoff()
        XCTAssertFalse(b.ready(uptime:1e9))
        for delay in [30,60,120,240,300,300] {
            b.schedule(uptime:1000)
            XCTAssertFalse(b.ready(uptime:1000+Double(delay)-1))
            XCTAssertTrue(b.ready(uptime:1000+Double(delay)))
        }
        b.schedule(uptime:.nan)
        XCTAssertFalse(b.ready(uptime:1e9))
    }
    func testObservationAndExternalConfirmationAreSeparate() {
        let rows = (0...70).map { sample(820000000 + Double($0) * 60) }
        let unchecked = HoldAssessment.evaluate(rows,adapterSwitching:SwitchEvidence.unknown.switching)
        XCTAssertEqual(unchecked.status,.inconclusive)
        XCTAssertTrue(unchecked.summary.contains(PizzaLanguage.current == .korean ? "미확인" : "unverified"))
        XCTAssertEqual(HoldAssessment.evaluate(rows,adapterSwitching:SwitchEvidence.steady.switching).status,.consistent)
        XCTAssertEqual(HoldAssessment.evaluate(rows,adapterSwitching:SwitchEvidence.switched.switching).status,.failed)
    }
    func testTargetRoundTripAndLegacyDefault() throws {
        let rows = [sample(812300000.1),sample(812300000.2)]
        let old = try TrialFile.encode(rows)
        XCTAssertNil(try TrialFile.capture(old).target)
        for target in Care.trialTargets {
            let bytes = try TrialFile.encode(rows,target:target)
            let result = try TrialFile.capture(bytes)
            XCTAssertEqual(result.target,target)
            XCTAssertEqual(result.rows.map(\.date),rows.map(\.date))
            XCTAssertEqual(try TrialFile.decode(bytes).count,2)
        }
    }
    func testRejectMixedOrInvalidTargets() throws {
        let row = sample(812300000)
        let old = try TrialFile.encode([row])
        let low = try TrialFile.encode([row],target:45)
        let high = try TrialFile.encode([row],target:75)
        for mixed in [low+high,low+old,old+high] {
            XCTAssertThrowsError(try TrialFile.capture(mixed))
        }
        XCTAssertThrowsError(try TrialFile.encode([row],target:47))
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:old) as? [String:Any])
        for invalid: Any in [false, 59, 60.25, "60", NSNull()] as [Any] {
            raw["trialTarget"] = invalid
            XCTAssertThrowsError(try TrialFile.capture(JSONSerialization.data(withJSONObject:raw)))
        }
    }
}
