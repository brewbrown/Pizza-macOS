// SPDX-License-Identifier: MPL-2.0
import XCTest
import IOKit.ps
@testable import PizzaCore

final class TelemetryTests: XCTestCase {
    private let timestamp = Date(timeIntervalSince1970: 1_700_000_057)

    private func sample(_ pack: [String: Any] = [:], iops: Any? = nil,
                        extras: [String: Any] = [:]) throws -> Sample {
        var d: [String: Any] = [kIOPSCurrentCapacityKey: 80, kIOPSMaxCapacityKey: 100,
                               kIOPSIsChargingKey: false, kIOPSPowerSourceStateKey: kIOPSACPowerValue]
        d[kIOPSTemperatureKey] = iops
        var properties = extras
        properties["PackBatteryData"] = pack
        return try XCTUnwrap(Reader.decode(d, extras: properties, at: timestamp))
    }

    func testPackEstimateAndPrivacy() throws {
        let s = try sample(["Temperature": 3125, "VirtualTemperature": 3125,
                            "AppleRawCurrentCapacity": 3750, "AppleRawMaxCapacity": 5000,
                            "Serial": "private-pack-id"], extras: ["UpdateTime": 1_700_000_000])
        XCTAssertEqual(try XCTUnwrap(s.temperatureC), 31.25, accuracy: 0.0001)
        XCTAssertEqual(s.temperatureSource, "AppleSmartBatteryPack.BatteryData.Temperature")
        XCTAssertTrue(s.temperatureIsEstimate)
        XCTAssertEqual(s.rawCurrent, 3750)
        XCTAssertEqual(s.rawCapacitySource, "AppleSmartBatteryPack.BatteryData")
        XCTAssertEqual(s.percent, 80)
        XCTAssertEqual(s.registryAge(at: timestamp), 57)
        let encoded = try JSONEncoder().encode(s)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-pack-id"))
        let restored = try JSONDecoder().decode(Sample.self, from: encoded)
        XCTAssertTrue(restored.temperatureIsEstimate)
        XCTAssertEqual(restored.registryUpdatedAt, s.registryUpdatedAt)
        XCTAssertEqual(restored.rawCapacitySource, s.rawCapacitySource)
    }

    func testTemperatureRereadIsBoundedAndKeepsFailureReason() throws {
        let fields = ["UpdateTime": timestamp.timeIntervalSince1970]
        let valid = try sample(["Temperature": 2625],extras:fields)
        for (pack, reason): ([String:Any],TemperatureIssue) in [
            ([:], .missing), (["Temperature":0], .invalid),
            (["Temperature":2625,"VirtualTemperature":2635],.disagreement)
        ] {
            let missing = try sample(pack, extras:fields)
            var count = 0
            let row = Reader.retryMissingTemperature {
                count += 1
                return count == 1 ? missing : valid
            }
            XCTAssertEqual(count,2)
            XCTAssertEqual(row?.temperatureC,26.25)
            XCTAssertEqual(row?.temperatureIssue,reason)
            count = 0
            let failed = Reader.retryMissingTemperature { count += 1; return missing }
            XCTAssertEqual(count,2)
            XCTAssertNil(failed?.temperatureC)
            XCTAssertEqual(failed?.temperatureIssue,reason)
        }
        var count = 0
        _ = Reader.retryMissingTemperature { count += 1; return valid }
        XCTAssertEqual(count,1)
    }

    func testTemperatureRereadDoesNotCrossBatteryUpdates() throws {
        let before = try sample(extras:["UpdateTime":timestamp.timeIntervalSince1970 - 1])
        let later = try sample(["Temperature":2900], extras:["UpdateTime":timestamp.timeIntervalSince1970])
        var readings = [before,later]
        let row = Reader.retryMissingTemperature { readings.removeFirst() }
        XCTAssertNil(row?.temperatureC)
        XCTAssertEqual(row?.registryUpdatedAt,before.registryUpdatedAt)
    }

    func testPublicDegreesAndVirtualFallback() throws {
        let s = try sample(["Temperature": 3125], iops: 36)
        XCTAssertEqual(s.temperatureC, 36)
        XCTAssertEqual(s.temperatureSource, "IOPS.Temperature")
        XCTAssertFalse(s.temperatureIsEstimate)
        let v = try sample(["VirtualTemperature": 3145])
        XCTAssertTrue(v.temperatureIsEstimate)
        XCTAssertEqual(v.temperatureSource, "AppleSmartBatteryPack.BatteryData.VirtualTemperature")
        XCTAssertEqual(try XCTUnwrap(v.temperatureC), 31.45, accuracy: 0.0001)
    }

    func testUntrustedTemperatureInputs() throws {
        let invalid: [[String: Any]] = [[:], ["Temperature": true], ["Temperature": 0],
                                       ["Temperature": 35000], ["Temperature": Double.nan],
                                       ["Temperature": 3125, "VirtualTemperature": 3135],
                                       ["Temperature": "unknown", "VirtualTemperature": 3125]]
        for pack in invalid {
            let s = try sample(pack, iops: false)
            XCTAssertNil(s.temperatureC)
            XCTAssertNil(s.temperatureSource)
            XCTAssertFalse(s.temperatureIsEstimate)
        }
    }

    func testRegistryFreshnessIndependentOfReadTime() throws {
        let s = try sample(extras: ["UpdateTime": timestamp.timeIntervalSince1970 - 180])
        XCTAssertTrue(s.registryIsFresh(at: timestamp))
        XCTAssertFalse(s.registryIsFresh(at: timestamp.addingTimeInterval(1)))
        XCTAssertNil(s.registryAge(at: timestamp.addingTimeInterval(-181)))
        for bad: Any in [0.0, timestamp.timeIntervalSince1970 + 1, Double.infinity] {
            let badSample = try sample(extras: ["UpdateTime": bad])
            XCTAssertNil(badSample.registryUpdatedAt)
            XCTAssertFalse(badSample.registryIsFresh(at: timestamp))
        }
    }

    func testOriginalSampleFormatAndNoMixedCapacityPairs() throws {
        let json = #"{"charging":false,"date":"2001-01-01T00:00:00Z","onAC":true,"percent":80}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let s = try decoder.decode(Sample.self, from: Data(json.utf8))
        XCTAssertNil(s.registryUpdatedAt)
        XCTAssertNil(s.temperatureSource)
        XCTAssertNil(s.rawCapacitySource)
        XCTAssertNil(s.adapterWatts)
        XCTAssertNil(s.systemLoadWatts)
        XCTAssertNil(s.inputWatts)
        XCTAssertNil(s.batteryWatts)
        XCTAssertNil(s.fullyCharged)
        XCTAssertFalse(s.temperatureIsEstimate)
        let partial = try sample(["AppleRawCurrentCapacity": 3750], extras: ["AppleRawMaxCapacity": 5000])
        XCTAssertNil(partial.rawRatioPercent)
        XCTAssertNil(partial.rawCapacitySource)
    }

    func testCapacityProvenanceAndInvalidCounterFallback() throws {
        let pair = ["AppleRawCurrentCapacity": 3100, "AppleRawMaxCapacity": 5000]
        let root = try sample(extras: pair)
        XCTAssertEqual(root.rawCapacitySource, "AppleSmartBattery")
        let nested = try sample(extras: ["BatteryData": pair, "AppleRawCurrentCapacity": 2500,
                                         "AppleRawMaxCapacity": 4000])
        XCTAssertEqual(nested.rawCapacitySource, "AppleSmartBattery.BatteryData")
        XCTAssertEqual(nested.rawCurrent, 3100)
        for bad: Any in [true, -1, 5001, 3100.5] {
            let s = try sample(pair, extras: ["AppleRawCurrentCapacity": bad, "AppleRawMaxCapacity": 5000])
            XCTAssertEqual(s.rawCapacitySource, "AppleSmartBatteryPack.BatteryData")
            XCTAssertEqual(s.rawRatioPercent, 62)
        }
    }

    func testBadCurrentCannotBecomeZero() throws {
        for value: Any in [false, 0.1, -0.1, Double.nan] {
            XCTAssertNil(try sample(extras: ["Amperage": value]).milliamps)
        }
        for value in [-432, 0, 432] {
            XCTAssertEqual(try sample(extras: ["Amperage": value]).milliamps, value)
        }
    }

    func testAdapterRatingAndMeasuredInputAreDistinct() throws {
        // Synthetic laptop readings keep adapter rating, input and load distinct.
        let s = try sample(extras: [
            "AdapterDetails":["Watts":90,"SerialString":"never-store-serial"],
            "PowerTelemetryData":["SystemPowerIn":31250,"SystemLoad":28750,"BatteryPower":12345],
            "Voltage":12000,"Amperage":0,"FullyCharged":false,"ExternalConnected":true
        ])
        XCTAssertEqual(s.adapterWatts,90)
        XCTAssertEqual(s.inputWatts,31.25)
        XCTAssertEqual(s.systemLoadWatts,28.75)
        XCTAssertEqual(s.batteryWatts,0)
        XCTAssertEqual(s.fullyCharged,false)
        let data = try JSONEncoder().encode(s)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("never-store-serial"))
        let read = try JSONDecoder().decode(Sample.self,from:data)
        XCTAssertEqual(read.adapterWatts,s.adapterWatts)
        XCTAssertEqual(read.batteryWatts,s.batteryWatts)
        XCTAssertEqual(read.inputWatts,s.inputWatts)
        XCTAssertEqual(read.systemLoadWatts,s.systemLoadWatts)
        XCTAssertEqual(read.fullyCharged,s.fullyCharged)
    }

    func testBatteryPowerUsesSignedVoltageCurrentProduct() throws {
        for current in [-1500,0,1500] {
            let s = try sample(extras:["Voltage":12000, "Amperage":current,
                "AdapterWatts":96, "AdapterDetails":["Watts":65],
                "PowerTelemetryData":["SystemPowerIn":0, "SystemLoad":18000]])
            XCTAssertEqual(s.adapterWatts,96)
            XCTAssertEqual(s.batteryWatts,Double(current)*0.012)
            XCTAssertEqual(s.inputWatts,0)
            XCTAssertEqual(s.systemLoadWatts,18)
        }
        XCTAssertNil(try sample(extras:["Amperage":1500]).batteryWatts)
        XCTAssertNil(try sample(extras:["Voltage":12000]).batteryWatts)
        XCTAssertNil(try sample(extras:["AdapterWatts":65, "ExternalConnected":false]).adapterWatts)
    }

    func testInvalidPowerNumbersDoNotOverflowOrFabricateReadings() throws {
        for invalid: Any in [false, "0", 0.33, Double.nan, Double.infinity, Int.min, UInt64.max, 500_001] {
            let s = try sample(extras:[
                "PowerTelemetryData":["SystemPowerIn":invalid, "SystemLoad":invalid],
                "AdapterWatts":invalid, "Voltage":invalid, "Amperage":invalid, "CycleCount":invalid
            ])
            XCTAssertNil(s.inputWatts)
            XCTAssertNil(s.systemLoadWatts)
            XCTAssertNil(s.adapterWatts)
            XCTAssertNil(s.batteryWatts)
            XCTAssertNil(s.milliamps)
            XCTAssertNil(s.millivolts)
            XCTAssertNil(s.cycles)
        }
        let s = try sample(extras:["PowerTelemetryData":["SystemLoad":-1], "AdapterWatts":0,
                                   "Voltage":0, "Amperage":0,"FullyCharged":1])
        XCTAssertNil(s.systemLoadWatts)
        XCTAssertNil(s.adapterWatts)
        XCTAssertNil(s.batteryWatts)
        XCTAssertNil(s.fullyCharged)
    }

    func testFullRequiresBothCompletionAndActualFullCapacity() throws {
        var fields: [String: Any] = [kIOPSCurrentCapacityKey: 95, kIOPSMaxCapacityKey: 100,
            kIOPSIsChargingKey:false, kIOPSPowerSourceStateKey:kIOPSACPowerValue, kIOPSIsChargedKey:true]
        func complete(_ extra: [String:Any] = [:]) throws -> Bool? {
            try XCTUnwrap(Reader.decode(fields, extras:extra, at:timestamp)).fullyCharged
        }
        XCTAssertEqual(try complete(),false)
        fields[kIOPSCurrentCapacityKey] = 100
        XCTAssertEqual(try complete(),true)
        XCTAssertEqual(try complete(["FullyCharged":false]),false)
        XCTAssertEqual(try complete(["ExternalConnected":false]),false)
        fields[kIOPSIsFinishingChargeKey] = true
        XCTAssertEqual(try complete(),false)
        fields[kIOPSIsFinishingChargeKey] = false
        fields[kIOPSIsChargingKey] = true
        XCTAssertEqual(try complete(),false)
        fields[kIOPSIsChargingKey] = false
        fields[kIOPSIsChargedKey] = nil
        XCTAssertNil(try complete())
        XCTAssertEqual(try complete(["FullyCharged":true]),true)
        fields[kIOPSCurrentCapacityKey] = 999
        fields[kIOPSMaxCapacityKey] = 1000
        XCTAssertEqual(try complete(["FullyCharged":true]),false)
    }

    private func observed(_ time: Double, age: Double? = 0, percent: Int = 80, charging: Bool = false,
                          ac: Bool = true, current: Int? = 0, raw: Int = 4000, source: String? = "root") -> Sample {
        let date = timestamp.addingTimeInterval(time)
        return Sample(date:date, percent:percent, onAC:ac, charging:charging, temperatureC:nil,
                      cycles:nil, millivolts:12000, milliamps:current, externalConnected:ac,
                      rawCurrent:raw, rawMax:5000,
                      registryUpdatedAt:age.map { date.addingTimeInterval(-$0) },
                      temperatureSource:nil, rawCapacitySource:source)
    }

    func testConflictsRejectIdleGainAndOpposingDirections() {
        let idle = observed(0)
        XCTAssertTrue(observed(60,percent:81,current:-500).conflicts(with:idle))
        XCTAssertTrue(observed(60,raw:4050).conflicts(with:idle))
        XCTAssertTrue(observed(60,percent:79,current:200).conflicts(with:idle))
        XCTAssertTrue(observed(60,percent:79,current:-200,raw:4050).conflicts(with:idle))
        XCTAssertFalse(observed(60,percent:79,current:-200,raw:3950).conflicts(with:idle))
        let start = observed(0,charging:true,current:1200)
        XCTAssertTrue(observed(60,percent:79,charging:true,current:1100).conflicts(with:start))
        XCTAssertTrue(observed(60,percent:81,charging:true,current:-400).conflicts(with:start))
        XCTAssertFalse(observed(60,percent:81,charging:true,current:1100,raw:4050).conflicts(with:start))
    }

    func testOverlappingAndReversedRegistryUpdates() {
        let first = observed(0)
        XCTAssertFalse(observed(15,age:15).conflicts(with:first))
        XCTAssertTrue(observed(15,age:15,percent:79).conflicts(with:first))
        XCTAssertTrue(observed(15,age:15,charging:true).conflicts(with:first))
        XCTAssertTrue(observed(15,age:15,current:-80).conflicts(with:first))
        XCTAssertTrue(observed(15,age:15,raw:3990).conflicts(with:first))
        XCTAssertTrue(observed(15,age:16).conflicts(with:first))
    }

    func testIncomparableReadingsDoNotCreateFalseTrends() {
        let first = observed(0)
        for age: Double? in [nil,181,-10] {
            XCTAssertFalse(observed(60,age:age,percent:81).conflicts(with:first))
        }
        XCTAssertFalse(observed(181,percent:81).conflicts(with:first))
        XCTAssertFalse(observed(90,percent:81).conflicts(with:observed(0,age:120)))
        XCTAssertFalse(observed(60,raw:4050,source:"pack").conflicts(with:first))
        XCTAssertFalse(observed(60,raw:4050,source:nil).conflicts(with:observed(0,source:nil)))
        XCTAssertFalse(observed(60,percent:81,charging:true).conflicts(with:first))
        XCTAssertFalse(observed(60,percent:79,ac:false).conflicts(with:first))
        XCTAssertFalse(observed(60,percent:80,current:-100).conflicts(with:first))
    }
}
