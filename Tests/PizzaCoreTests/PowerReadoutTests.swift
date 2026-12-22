// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class PowerReadoutTests:XCTestCase {
    private let now = Date(timeIntervalSince1970:10000)
    private func value(_ i:Int?, _ w:Double?, ac:Bool = true, charging:Bool = false, conflict:Bool = false, age:Double = 0) -> PowerReadout {
        let s = Sample(date:now,percent:80,onAC:ac,charging:charging,temperatureC:29,cycles:60,millivolts:12000,
                       milliamps:i,externalConnected:ac,rawCurrent:nil,rawMax:nil,registryUpdatedAt:now.addingTimeInterval(-age),
                       temperatureSource:nil,adapterWatts:65,systemLoadWatts:17,inputWatts:17,batteryWatts:w)
        return PowerReadout(s,now:now,conflict:conflict)
    }
    func testRegisteredTargetDoesNotImplyBatteryDischargeOrHold() {
        let idle = value(0,0)
        XCTAssertEqual(idle.connectionLabel,PizzaLanguage.current == .korean ? "어댑터 연결" : "Adapter connected")
        let label = idle.trialObservation(target:50,saved:50,registration:.limit(50),full:.notObserved)
        XCTAssertEqual(label,PizzaLanguage.current == .korean ? "50% 등록 확인 · 전류 0 mA · 잔량 변화 대기" : "50% registered · Current 0 mA · Waiting for level change")
        let draining = value(-2500,-30)
        XCTAssertEqual(draining.connectionLabel,PizzaLanguage.current == .korean ? "어댑터 연결" : "Adapter connected")
        XCTAssertEqual(draining.trialObservation(target:50,saved:50,registration:.limit(50),full:.notObserved),
                       PizzaLanguage.current == .korean ? "50% 등록 확인 · 방전 중 · 잔량 48~52%에서 70분 관측 시작" : "50% registered · Discharging · 70 min observation starts at 48–52%")
        XCTAssertEqual(value(-500,-6,ac:false).connectionLabel,PizzaLanguage.current == .korean ? "배터리 전원" : "On battery")
        XCTAssertEqual(value(0,0,age:181).connectionLabel,PizzaLanguage.current == .korean ? "전원 미확인" : "Power unknown")
    }
    func testUnmatchedRegistrationOrOverrideCannotLookActive() {
        let v = value(-2500,-30)
        for pair: (Int?,PowerRegistration) in [(50,.limit(80)),(nil,.limit(50)),(80,.limit(50)),(50,.none),(50,.ambiguous),(50,.unknown)] {
            XCTAssertFalse(v.trialObservation(target:50,saved:pair.0,registration:pair.1,full:.notObserved).contains(PizzaLanguage.current == .korean ? "방전 중" : "Discharging"))
        }
        for flag in [FullRequest.unknown, .requested] {
            XCTAssertFalse(v.trialObservation(target:50,saved:50,registration:.limit(50),full:flag).contains(PizzaLanguage.current == .korean ? "방전 중" : "Discharging"))
        }
    }
    func testEnteringBandNeverClaimsSustainedHold() {
        let s = Sample(date:now,percent:52,onAC:true,charging:false,temperatureC:30,cycles:100,millivolts:12000,
                       milliamps:0,externalConnected:true,rawCurrent:nil,rawMax:nil,registryUpdatedAt:now,
                       temperatureSource:nil,adapterWatts:65,systemLoadWatts:35,inputWatts:35,batteryWatts:0)
        let display = PowerReadout(s,now:now,conflict:false)
        XCTAssertEqual(display.trialObservation(target:50,saved:50,registration:.limit(50),full:.notObserved),
                       PizzaLanguage.current == .korean ? "50% 등록 확인 · 관측 범위 진입 · 전류 0 mA" : "50% registered · In observation range · Current 0 mA")
    }
    func testShowsRealIdleAndRatingSeparately() {
        let v = value(0,0)
        XCTAssertEqual(v.battery,0)
        XCTAssertEqual(v.input,17)
        XCTAssertEqual(v.sample?.adapterWatts,65)
        XCTAssertEqual(v.mode,PizzaLanguage.current == .korean ? "충전 안 함" : "Not charging")
        XCTAssertEqual(v.menu(["input","percent"]),PizzaLanguage.current == .korean ? "80%  입17.0W" : "80%  In 17.0W")
        XCTAssertEqual(v.menu([]),"")
    }
    func testNoFalseZeroOrInputWhileDisconnected() {
        XCTAssertNil(value(nil,nil).battery)
        XCTAssertNil(value(-10,0).battery)
        XCTAssertNil(value(-500,-6,ac:false).input)
        XCTAssertEqual(value(-500,-6,ac:false).menu(["battery"]),PizzaLanguage.current == .korean ? "배−6.0W" : "Bat −6.0W")
        XCTAssertEqual(value(1000,12,charging:true).menu(["battery","state"]),PizzaLanguage.current == .korean ? "배+12.0W  충전 중" : "Bat +12.0W  Charging")
        XCTAssertEqual(value(1,0.012).menu(["battery"]),PizzaLanguage.current == .korean ? "배+12mW" : "Bat +12mW")
    }
    func testMissingStaleOrContradictoryData() {
        for v in [value(0,0,conflict:true),value(0,0,age:181),value(-500,-6,charging:true)] {
            XCTAssertNil(v.sample)
            XCTAssertNil(v.load)
            XCTAssertNil(v.battery)
            XCTAssertEqual(v.menu(["input","battery"]),PizzaLanguage.current == .korean ? "입—  배—" : "In —  Bat —")
        }
    }
    private func temperature(_ degrees:Double?, sampleAge:Double = 0, registryAge:Double? = 0,
                             estimated:Bool = false, acConflict:Bool = false) -> PowerReadout {
        let source = estimated ? "AppleSmartBatteryPack.BatteryData.Temperature" : "IOPS.Temperature"
        let row = Sample(date:now.addingTimeInterval(-sampleAge),percent:80,onAC:true,charging:false,
                         temperatureC:degrees,cycles:nil,millivolts:12000,milliamps:0,
                         externalConnected:!acConflict,rawCurrent:nil,rawMax:nil,
                         registryUpdatedAt:registryAge.map { now.addingTimeInterval(-$0) },
                         temperatureSource:source,systemLoadWatts:21,inputWatts:21,batteryWatts:0)
        return PowerReadout(row,now:now,conflict:false)
    }
    func testFreshTemperatureSurvivesPowerDisagreementWithoutRestoringPower() {
        let v = temperature(34.7,estimated:true,acConflict:true)
        XCTAssertEqual(v.temperatureLabel,PizzaLanguage.current == .korean ? "배터리 온도 추정" : "Estimated battery temperature")
        XCTAssertEqual(v.temperatureValue,34.7)
        XCTAssertEqual(v.temperature,"34.7°C")
        XCTAssertEqual(v.menu(["input","battery","temp"]),PizzaLanguage.current == .korean ? "입—  배—  34.7°C" : "In —  Bat —  34.7°C")
        XCTAssertNil(v.sample)
        XCTAssertNil(v.load)
        XCTAssertEqual(value(0,0,conflict:true).temperature,"29.0°C")
        XCTAssertEqual(temperature(34.7).temperatureLabel,PizzaLanguage.current == .korean ? "배터리 온도" : "Battery temperature")
    }
    func testTemperatureRequiresOrderedFreshObservationAndRegistryTimes() {
        XCTAssertEqual(temperature(34.7,sampleAge:180,registryAge:180).temperatureValue,34.7)
        for row in [temperature(34.7,registryAge:180.1),temperature(34.7,registryAge:nil),
                    temperature(34.7,sampleAge:-1),temperature(34.7,registryAge:-1),
                    temperature(34.7,sampleAge:10,registryAge:5),
                    temperature(34.7,sampleAge:181,registryAge:181),
                    PowerReadout(nil,now:now,conflict:false)] {
            XCTAssertNil(row.temperatureValue)
            XCTAssertEqual(row.temperature,"—")
            XCTAssertEqual(row.menu(["temp"]),"—°C")
        }
    }
    func testTemperatureRangeAndMissingValuesDoNotHideValidPower() {
        for t:Double? in [nil,.nan,.infinity,-Double.infinity,-20.1,100.1] {
            let v = temperature(t)
            XCTAssertNil(v.temperatureValue)
            XCTAssertEqual(v.temperature,"—")
            XCTAssertEqual(v.menu(["input","temp"]),PizzaLanguage.current == .korean ? "입21.0W  —°C" : "In 21.0W  —°C")
        }
        for t:Double in [-20,0,100] { XCTAssertEqual(temperature(t).temperatureValue,t) }
    }
}
