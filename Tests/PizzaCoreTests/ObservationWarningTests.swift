// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class ObservationWarningTests: XCTestCase {
    private var watch = ObservationWatch()
    private var id = UUID()
    private func sample(_ percent: Int = 50, _ temp: Double = 35, ac: Bool = true) -> Sample {
        let now = Date()
        return Sample(date:now,percent:percent,onAC:ac,charging:false,temperatureC:temp,cycles:nil,
                      millivolts:nil,milliamps:0,externalConnected:ac,rawCurrent:nil,rawMax:nil,
                      registryUpdatedAt:now,temperatureSource:nil)
    }
    private func check(_ t:Double, _ row:Sample?, heat:HeatGuard.State = .normal,
                       manual:Int? = 50, reg:PowerRegistration = .limit(50),
                       full:FullRequest = .notObserved) -> Set<ObservationWarning> {
        watch.evaluate(id:id,uptime:t,heat:heat,row:row,manual:manual,registration:reg,override:full)
    }
    func testHeatIsImmediateEvenWithoutTelemetry() {
        XCTAssertEqual(check(0,nil,heat:.serious),[.serious])
        XCTAssertEqual(check(10,nil,heat:.critical),[.critical])
        XCTAssertEqual(check(13,sample(),heat:.cooling),[])
    }
    func testSustainedSensorLossAndRecovery() {
        for t in stride(from:0.0,through:270,by:30) { XCTAssertTrue(check(t,nil).isEmpty) }
        XCTAssertEqual(check(300,nil),[.telemetry])
        XCTAssertTrue(check(301,sample()).isEmpty)
    }
    func testTemporaryFullAndUnpluggingDontCauseLimitWarning() {
        for t in stride(from:0.0,through:600,by:30) {
            XCTAssertTrue(check(t,sample(85),reg:.none,full:.requested).isEmpty)
        }
        for t in stride(from:630.0,through:1080,by:30) {
            XCTAssertTrue(check(t,sample(80,ac:false),reg:.none).isEmpty)
        }
    }
    func testNoSleepOrLongGapCountedAsEvidence() {
        for t in stride(from:0.0,through:270,by:30) { XCTAssertTrue(check(t,sample(80)).isEmpty) }
        watch.interrupt()
        XCTAssertTrue(check(300,sample(80)).isEmpty)
        XCTAssertTrue(check(3600,sample(80)).isEmpty)
        for t in stride(from:3630.0,through:3870,by:30) { XCTAssertTrue(check(t,sample(80)).isEmpty) }
        id = UUID()
        XCTAssertTrue(check(3900,sample(80)).isEmpty)
    }
    func testLimitReadbackAndTemperatureAreSeparateFromThermalState() {
        for t in stride(from:0.0,through:270,by:30) {
            XCTAssertTrue(check(t,sample(50,40),reg:.none).isEmpty)
        }
        XCTAssertEqual(check(300,sample(50,40),reg:.none),[.limit,.warmPack])
        XCTAssertEqual(check(305,sample(50,40)),[.warmPack])
        XCTAssertTrue(check(315,sample()).isEmpty)
    }
    func testNormalDriftAndAboveLimit() {
        for t in stride(from:0.0,through:360,by:30) {
            XCTAssertTrue(check(t,sample(44)).isEmpty)
        }
        for t in stride(from:390.0,through:660,by:30) {
            XCTAssertTrue(check(t,sample(53)).isEmpty)
        }
        XCTAssertEqual(check(690,sample(53)),[.limit])
        XCTAssertTrue(check(720,sample(52)).isEmpty)
    }
    func testInitialDescentIsNotAnOverrunButWakeOvershootIs() {
        for t in stride(from:0.0,through:600,by:30) {
            XCTAssertTrue(check(t,sample(80)).isEmpty)
        }
        XCTAssertTrue(check(630,sample(50)).isEmpty)
        watch.interrupt()
        for t in stride(from:900.0,through:1170,by:30) {
            XCTAssertTrue(check(t,sample(80)).isEmpty)
        }
        XCTAssertEqual(check(1200,sample(80)),[.limit])
    }
    func testUnknownReadingsDoNotClaimLimitLoss() {
        for t in stride(from:0.0,through:270,by:30) {
            XCTAssertTrue(check(t,sample(),manual:nil,reg:.unknown).isEmpty)
        }
        XCTAssertEqual(check(300,sample(),manual:nil,reg:.unknown),[.telemetry])
    }
}
