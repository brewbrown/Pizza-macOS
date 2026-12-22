// SPDX-License-Identifier: MPL-2.0
import XCTest
import IOKit.ps
@testable import PizzaCore

final class ReaderCoherenceTests: XCTestCase {
    private let epoch = 1_700_000_000
    private var battery: [String: Any] {
        [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSIsPresentKey: true,
         kIOPSCurrentCapacityKey: 160, kIOPSMaxCapacityKey: 200,
         kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargingKey: false]
    }
    private var registry: [String: Any] {
        ["UpdateTime": epoch, "BatteryInstalled": true, "ExternalConnected": true,
         "CurrentCapacity": 80, "MaxCapacity": 100, "IsCharging": false,
         "Amperage": 0, "Voltage": 12_000]
    }
    private func sample(_ sources: [[String: Any]]? = nil, fields: [String: Any]? = nil,
                        pack: [String: Any] = [:], age: Int = 15) -> Sample? {
        Reader.coherentSample(sources ?? [battery], registry:fields ?? registry, pack:pack,
                              endUpdate:epoch, at:Date(timeIntervalSince1970:Double(epoch + age)))
    }

    func testRequiresExactlyOneExplicitlyPresentInternalSource() throws {
        var absent = battery
        absent[kIOPSIsPresentKey] = false
        let ups = [kIOPSTypeKey: "UPS"]
        XCTAssertNil(sample([]))
        XCTAssertNil(sample([ups, absent]))
        XCTAssertNil(sample([battery, battery]))
        XCTAssertNil(sample([battery, [:]]))
        var uncertain = battery
        uncertain[kIOPSIsPresentKey] = nil
        XCTAssertNil(sample([uncertain]))
        uncertain[kIOPSIsPresentKey] = 1
        XCTAssertNil(sample([battery, uncertain]))
        let valid = try XCTUnwrap(sample([ups, absent, battery]))
        XCTAssertEqual(valid.percent, 80)
        XCTAssertEqual(valid.batteryWatts, 0)
    }

    func testRegistryMustStayFreshAndUnchangedThroughoutRead() {
        XCTAssertNotNil(sample(age:180))
        XCTAssertNil(sample(age:181))
        XCTAssertNil(sample(age:-1))
        var changed = registry
        changed["UpdateTime"] = epoch - 1
        XCTAssertNil(sample(fields:changed))
        for value: Any? in [nil, true, "unknown", epoch + 1] {
            XCTAssertNil(Reader.coherentSample([battery], registry:registry, pack:[:],
                endUpdate:value, at:Date(timeIntervalSince1970:Double(epoch + 5))))
        }
    }

    func testMissingContradictoryAndInvalidMeasurementsAreRejected() {
        for key in ["IsCharging", "ExternalConnected", "Amperage", "Voltage", "UpdateTime",
                    "CurrentCapacity", "MaxCapacity"] {
            var missing = registry
            missing[key] = nil
            XCTAssertNil(sample(fields:missing), key)
        }
        let bad: [String: Any] = ["IsCharging":true, "ExternalConnected":false,
                                  "BatteryInstalled":false, "Amperage":false,
                                  "Voltage":0, "CurrentCapacity":81, "MaxCapacity":0]
        for (key, value) in bad {
            var changed = registry
            changed[key] = value
            XCTAssertNil(sample(fields:changed), key)
        }
    }

    func testSignAndPowerStateAreCheckedWithoutAssumingConnectionImpliesAC() throws {
        var source = battery
        var fields = registry
        fields["Amperage"] = 500
        XCTAssertNil(sample(fields:fields))
        source[kIOPSIsChargingKey] = true
        fields["IsCharging"] = true
        XCTAssertEqual(sample([source], fields:fields)?.batteryWatts, 6)
        fields["Amperage"] = -500
        XCTAssertNil(sample([source], fields:fields))
        source[kIOPSPowerSourceStateKey] = kIOPSBatteryPowerValue
        fields["Amperage"] = 500
        XCTAssertNil(sample([source], fields:fields))
        source[kIOPSIsChargingKey] = false
        fields["IsCharging"] = false
        fields["Amperage"] = -500
        let row = try XCTUnwrap(sample([source], fields:fields))
        XCTAssertFalse(row.onAC)
        XCTAssertEqual(row.externalConnected, true)
        XCTAssertEqual(row.batteryWatts, -6)
    }

    func testOnlyUseBoundPackOrPublicTemperatureAndPreserveUnknown() throws {
        var fields = registry
        fields["PackBatteryData"] = ["Temperature": 9900]
        let unknown = try XCTUnwrap(sample(fields:fields))
        XCTAssertNil(unknown.temperatureC)
        XCTAssertNil(sample(pack:["Temperature":3500, "VirtualTemperature":3400])?.temperatureC)
        let estimate = try XCTUnwrap(sample(pack:["Temperature":3500]))
        XCTAssertEqual(estimate.temperatureC, 35)
        XCTAssertTrue(estimate.temperatureIsEstimate)
        var source = battery
        source[kIOPSTemperatureKey] = 36
        let direct = try XCTUnwrap(sample([source], pack:["Temperature":3500]))
        XCTAssertEqual(direct.temperatureC, 36)
        XCTAssertFalse(direct.temperatureIsEstimate)
    }
}
