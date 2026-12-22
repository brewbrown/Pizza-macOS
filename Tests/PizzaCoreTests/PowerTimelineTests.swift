// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class PowerTimelineTests: XCTestCase, @unchecked Sendable {
    private let start = Date(timeIntervalSince1970:1_735_689_600)
    private func time(_ n: Int) -> Date { start.addingTimeInterval(Double(n)) }
    private func sample(_ n: Int, lag: Int = 0, ac: Bool = true, charging: Bool = false,
                        input: Double? = 12, percent: Int = 60, temperature: Double? = 30.5) -> Sample {
        Sample(date:time(n), percent:percent, onAC:ac, charging:charging,
               temperatureC:temperature, cycles:nil, millivolts:nil,
               milliamps:ac ? (charging ? 1000 : 0) : -500,
               externalConnected:ac, rawCurrent:nil, rawMax:nil,
               registryUpdatedAt:time(n-lag), temperatureSource:nil,
               systemLoadWatts:12, inputWatts:input, batteryWatts:ac ? (charging ? 12 : 0) : -6)
    }

    func testPowerChartKeepsEqualChannelsAndZeroSeparateFromMissingInput() {
        var timeline = PowerTimeline()
        for row in [sample(0), sample(60), sample(120, input:nil), sample(180)] {
            timeline.append(row, now:row.date)
        }
        let rows = timeline.points(since:start, now:time(180), history:[])
        XCTAssertEqual(rows.map(\.inputWatts), [12,12,nil,12])
        XCTAssertEqual(rows.map(\.systemLoadWatts), [12,12,12,12])
        XCTAssertEqual(rows.map(\.batteryWatts), [0,0,0,0])
        XCTAssertEqual(rows.map(\.segment), [0,0,0,0])
    }

    func testLateTemperatureNeedsMatchingUninterruptedUpdate() {
        for pause in [true, false] {
            var t = PowerTimeline()
            t.append(sample(0, temperature:nil),now:start)
            if pause { t.interrupt() }
            t.append(sample(10,lag:10),now:time(10))
            let points = t.points(since:start,now:time(10),history:[])
            XCTAssertEqual(points.count,1)
            XCTAssertEqual(points.first?.temperatureC, pause ? nil : 30.5)
        }
    }

    func testRegistryIdentityAndRange() {
        var t = PowerTimeline()
        for r in [sample(5,lag:5),sample(25,lag:25),sample(65,lag:5)] { t.append(r,now:r.date) }
        let rows = t.points(since:start,now:time(100),history:[])
        XCTAssertEqual(rows.map(\.id), [start,time(60)])
        XCTAssertEqual(rows.map(\.segment), [0,0])
        XCTAssertEqual(t.points(since:time(1),now:time(100),history:[]).map(\.date),[time(60)])
        XCTAssertTrue(t.points(since:time(100),now:start,history:[]).isEmpty)
        XCTAssertTrue(t.points(since:start,now:time(86_461),history:[]).isEmpty)
        t.append(nil,now:time(86_461))
        XCTAssertTrue(t.points(since:start,now:time(100),history:[]).isEmpty)
    }

    func testNoLinesAcrossSleepConflictStaleSignalOrMissingRead() {
        var t = PowerTimeline()
        t.append(sample(0),now:start)
        t.interrupt()
        t.append(sample(30),now:time(30))
        t.append(sample(40),now:time(40),conflict:true)
        t.append(sample(60),now:time(60))
        t.append(sample(70,lag:181),now:time(70))
        t.append(sample(90),now:time(90))
        t.append(nil,now:time(100))
        t.append(sample(120),now:time(120))
        t.append(sample(481),now:time(481))
        t.append(sample(510),now:time(510))
        let rows = t.points(since:start,now:time(520),history:[])
        XCTAssertEqual(rows.map(\.segment), [0,1,2,3,4,5,5])
        XCTAssertEqual(rows.map(\.date),[0,30,60,90,120,481,510].map(time))
    }

    func testPowerTransitionsAndContradictoryDuplicate() {
        var t = PowerTimeline()
        for s in [sample(0),sample(10,lag:10,ac:false),sample(30),sample(60,charging:true),
                  sample(90,ac:false),sample(120,ac:false),sample(150,ac:false,charging:true),
                  sample(180,ac:false),sample(210,ac:false,percent:61)] {
            t.append(s,now:s.date)
        }
        let points = t.points(since:start,now:time(210),history:[])
        XCTAssertEqual(points.map(\.segment),[0,1,1,1,1,2,3])
        XCTAssertEqual(points.map(\.batteryWatts),[0,0,12,-6,-6,-6,-6])
    }

    func testMissingOrUnusableFieldsRemainMissing() {
        var t = PowerTimeline()
        t.append(sample(0,input:0),now:start)
        var bad = sample(30,input:nil)
        bad.systemLoadWatts = .infinity
        bad.batteryWatts = .nan
        t.append(bad,now:time(30))
        t.append(sample(60,input:501),now:time(60))
        t.append(sample(90,input:5.125),now:time(90))
        let rows = t.points(since:start,now:time(90),history:[])
        XCTAssertEqual(rows.map(\.inputWatts),[0,nil,nil,5.125])
        XCTAssertEqual(rows.map(\.systemLoadWatts),[12,nil,12,12])
        XCTAssertEqual(rows.map(\.batteryWatts),[0,nil,0,0])
        XCTAssertEqual(rows.map(\.segment),[0,0,0,0])
    }

    func testOverlappingRecordingDeduplicatesAndPreservesBothInterruptions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let history = BatteryHistory(url:dir.appendingPathComponent("index"))
        for n in [0,30,60,90] {
            if n == 60 { try await history.record(nil,now:time(55)) }
            try await history.record(sample(n),now:time(n))
        }
        let snapshot = try await history.snapshot(now:time(120))
        var t = PowerTimeline()
        for n in [30,60,90,120] {
            if n == 90 { t.interrupt() }
            t.append(sample(n+2,lag:2),now:time(n+2))
        }
        let result = t.points(since:start,now:time(125),history:Array(snapshot.points.reversed()))
        XCTAssertEqual(result.map(\.date), [0,30,60,90,120].map(time))
        XCTAssertEqual(result.map(\.segment),[0,0,1,2,2])
    }
}

extension PowerTimelineTests {
    func testSixMinuteBoundaryOnBothClocks() {
        let rows = [sample(0), sample(300), sample(660), sample(1021),
                    sample(1382, lag:1), sample(1742)]
        var timeline = PowerTimeline()
        for row in rows { timeline.append(row, now: row.date) }
        // 361s on either clock splits the path, 360s on both still connects.
        XCTAssertEqual(timeline.points(since:start, now:time(1742), history:[]).map(\.segment),
                       [0,0,0,1,2,3])
    }

    func testSavedAndLiveGraphAcrossHourSleepAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("index")
        let history = BatteryHistory(url:url)
        var timeline = PowerTimeline()
        for n in [3300,3600,3960,4020,4320] {
            if n == 4020 {
                timeline.interrupt()
                try await history.record(nil, now:time(4000))
            }
            timeline.append(sample(n),now:time(n))
            try await history.record(sample(n),now:time(n))
        }
        let saved = try await history.snapshot(now:time(4320))
        XCTAssertEqual(saved.last24Hours.observedSeconds,0)
        for source in [timeline,PowerTimeline()] {
            XCTAssertEqual(source.points(since:start,now:time(4320),history:saved.points).map(\.segment),
                           [0,0,0,1,1])
        }
        let reopened = BatteryHistory(url:url)
        for n in [4350,4650,5011] {
            try await reopened.record(sample(n),now:time(n))
        }
        let disk = try await BatteryHistory(url:url).snapshot(now:time(5011))
        XCTAssertEqual(PowerTimeline().points(since:start,now:time(5011),history:disk.points).map(\.segment),
                       [0,0,0,1,1,2,2,3])
        XCTAssertEqual(disk.last24Hours.observedSeconds,0)
    }
}

extension PowerTimelineTests {
    func testOldSavedBreaksAreNotGuessedFromElapsedTime() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let history = BatteryHistory(url:dir.appendingPathComponent("index"))
        try await history.record(sample(0),now:start)
        let snapshot = try await history.record(sample(300),now:time(300))
        let json = try JSONEncoder().encode(snapshot.points)
        var records = try XCTUnwrap(JSONSerialization.jsonObject(with:json) as? [[String:Any]])
        for i in records.indices { records[i].removeValue(forKey:"chartRun") }
        let legacy = try JSONDecoder().decode([HistoryPoint].self,from:JSONSerialization.data(withJSONObject:records))
        XCTAssertEqual(PowerTimeline().points(since:start,now:time(300),history:legacy).map(\.segment), [0,1])
    }
}
