// SPDX-License-Identifier: MPL-2.0
import XCTest
import IOKit.ps
@testable import PizzaCore

final class PolicyTests: XCTestCase {
    func testBandAndLatch() {
        var p = Policy()
        let results = [80,79,76,75,76,79,80,79,81].map {
            p.predict(percent: $0, onAC: true, temperatureC: nil, time: 1)
        }
        XCTAssertEqual(results, [.atLimit,.hold,.hold,.refill,.refill,.refill,.atLimit,.hold,.aboveLimit])
    }
    func testStartsInsideBand() {
        var p = Policy()
        XCTAssertEqual(p.predict(percent: 77, onAC: true, temperatureC: nil, time: 1, plan: Plan(band: 10)), .hold)
    }
    func testDisconnect() {
        var p = Policy()
        for (soc,ac,f) in [(62,true,Forecast.refill),(74,false,.battery),(74,true,.hold)] {
            XCTAssertEqual(p.predict(percent: soc, onAC: ac, temperatureC: nil, time: 2, plan: Plan(band: 10)), f)
        }
    }
    func testPlanChange() {
        var p = Policy()
        XCTAssertEqual(p.predict(percent: 70, onAC: true, temperatureC: nil, time: 0), .refill)
        XCTAssertEqual(p.predict(percent: 78, onAC: true, temperatureC: nil, time: 1, plan: Plan(band: 10)), .hold)
    }
    func testLowLimitRequiresExplicitSimulation() {
        var p = Policy()
        XCTAssertEqual(p.predict(percent: 80, onAC: true, temperatureC: nil, time: 0, plan: Plan(limit: 60)), .unsupported)
        let simulated = Plan(limit: 60, simulateLowLimit: true)
        for (soc, f) in [(80,Forecast.aboveLimit),(59,.hold),(55,.refill),(57,.refill),(60,.atLimit)] {
            XCTAssertEqual(p.predict(percent: soc, onAC: true, temperatureC: nil, time: 1, plan: simulated), f)
        }
    }
    func testSystemOverride() {
        var p = Policy()
        XCTAssertEqual(p.predict(percent: 95, onAC: true, temperatureC: 40, time: 1,
                                 plan: Plan(heatThreshold: 35), systemOverride: true), .systemManaged)
    }
    func testCoolingTimerAndReheat() {
        var p = Policy()
        for (time,temp,expected) in [(0,35,Forecast.cooling),(299,32,.cooling),(300,36,.cooling),
                                     (599,33,.cooling),(600,34,.refill),(601,36,.cooling)] {
            XCTAssertEqual(p.predict(percent: 60, onAC: true, temperatureC: Double(temp),
                                     time: Double(time), plan: Plan(heatThreshold: 35)), expected)
        }
    }
    func testNoSensor() {
        var p = Policy()
        let values: [Double?] = [nil, .nan, .infinity, 3500]
        for t in values {
            XCTAssertEqual(p.predict(percent: 50, onAC: true, temperatureC: t, time: 2, plan: Plan(heatThreshold: 35)), .noTemperature)
        }
    }
    func testInvalid() {
        var p = Policy()
        for plan in [Plan(limit: 0),Plan(limit: 101),Plan(band: -1),Plan(band: 21),Plan(heatThreshold: .nan)] {
            XCTAssertEqual(p.predict(percent: 50, onAC: true, temperatureC: nil, time: 0, plan: plan), .invalid)
        }
        for i in [-1,101] { XCTAssertEqual(p.predict(percent: i, onAC: true, temperatureC: nil, time: 2), .invalid) }
        XCTAssertEqual(p.predict(percent: 40, onAC: true, temperatureC: nil, time: 20), .refill)
        XCTAssertEqual(p.predict(percent: 79, onAC: true, temperatureC: nil, time: 10), .invalid)
    }
    func testAllStartLevels() {
        for limit in 80...100 {
            for band in 0...20 {
                for soc in 0...100 {
                    var p = Policy()
                    let expected: Forecast = soc > limit ? .aboveLimit : soc == limit ? .atLimit :
                        soc <= limit - band ? .refill : .hold
                    XCTAssertEqual(p.predict(percent: soc, onAC: true, temperatureC: nil, time: 0,
                                             plan: Plan(limit: limit, band: band)), expected)
                }
            }
        }
    }
    func testReaderRawAndPrivacy() throws {
        let d: [String: Any] = [kIOPSCurrentCapacityKey: 160, kIOPSMaxCapacityKey: 200, kIOPSIsChargingKey: false,
                                kIOPSPowerSourceStateKey: kIOPSACPowerValue, "Hardware Serial Number":"secret"]
        let e: [String:Any] = ["BatteryData":["AppleRawCurrentCapacity":3765,"AppleRawMaxCapacity":5000],"Serial":"secret"]
        let s = try XCTUnwrap(Reader.decode(d, extras: e, at: Date()))
        XCTAssertEqual(s.percent, 80)
        XCTAssertEqual(try XCTUnwrap(s.rawRatioPercent), 75.3, accuracy: 0.01)
        XCTAssertNil(s.temperatureC)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(s), as: UTF8.self).contains("secret"))
    }
    func testMissingAndInvalidFields() {
        let d: [String: Any] = [kIOPSCurrentCapacityKey: 80, kIOPSMaxCapacityKey: 100, kIOPSIsChargingKey: false,
                                kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue]
        for key in d.keys {
            var partial = d
            partial[key] = nil
            XCTAssertNil(Reader.decode(partial, extras: [:], at: Date()))
        }
        var faulty = d
        faulty[kIOPSMaxCapacityKey] = 0
        XCTAssertNil(Reader.decode(faulty, extras: [:], at: Date()))
    }
}
