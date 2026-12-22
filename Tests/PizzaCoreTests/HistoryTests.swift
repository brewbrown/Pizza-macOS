// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class HistoryTests: XCTestCase, @unchecked Sendable {
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("PizzaHistoryTests-\(UUID())/history-v1.json")
    private let start = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        super.tearDown()
    }

    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    private func sample(_ seconds: Double, percent: Int = 80, ac: Bool = true,
                        charging: Bool = false, temperature: Double? = nil, lag: Double? = 0,
                        amps: Int? = 0, external: Bool? = true, full: Bool? = nil) -> Sample {
        Sample(date: at(seconds), percent: percent, onAC: ac, charging: charging,
               temperatureC: temperature, cycles: nil, millivolts: nil, milliamps: ac ? amps : -375,
               externalConnected: ac ? external : false, rawCurrent: nil, rawMax: nil,
               registryUpdatedAt: lag.map { at(seconds - $0) },
               temperatureSource: "AppleSmartBatteryPack.private-test-field", fullyCharged: full)
    }

    func testSameUpdateRecoversOnlyMissingTemperature() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0), now:start)
        let recovered = try await history.record(sample(10, temperature:26.25, lag:10), now:at(10))
        XCTAssertEqual(recovered.points.count, 1)
        XCTAssertEqual(recovered.points.first?.temperatureC, 26.25)
        XCTAssertEqual(recovered.days.last?.maxTemperatureC, 26.25)
        XCTAssertEqual(recovered.last24Hours.observedSeconds, 0)
        try await history.record(sample(60), now:at(60))
        try await history.record(nil, now:at(61))
        let paused = try await history.record(sample(70, temperature:29, lag:10), now:at(70))
        XCTAssertNil(paused.points.last?.temperatureC)
        XCTAssertEqual(paused.days.last?.observedSeconds, 60)
    }

    func testNoWritesOnEmptyReadAndNoExtrapolation() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        let empty = try await history.snapshot(now:start)
        XCTAssertTrue(empty.days.isEmpty)
        XCTAssertEqual(empty.detailCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await history.record(sample(0, temperature:32), now:start)
        let same = try await history.record(sample(30, temperature:36, lag:30), now:at(30))
        XCTAssertEqual(same.points.count, 1)
        XCTAssertEqual(same.last24Hours.maxTemperatureC, 32)
        XCTAssertEqual(same.last24Hours.observedSeconds, 0)
        try await history.record(sample(180), now:at(180))
        let later = try await history.snapshot(now:at(900))
        XCTAssertEqual(later.last24Hours.observedSeconds, 180)
    }

    func testObservationGapsBadReadingsAndClockReversals() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0), now:start)
        try await history.record(sample(181), now:at(181))
        try await history.record(nil, now:at(191))
        try await history.record(sample(200), now:at(200))
        try await history.record(sample(205, lag:8), now:at(205)) // update moved back
        try await history.record(sample(220), now:at(220))
        try await history.record(sample(210), now:at(220))       // observation moved back
        try await history.record(sample(230), now:at(230))
        for invalid in [sample(240, lag:181), sample(240, lag:nil), sample(240, lag:-1),
                        sample(300), sample(240, percent:101), sample(241, ac:false, charging:true)] {
            try await history.record(invalid, now:at(250))
        }
        let state = try await history.record(sample(260), now:at(260))
        XCTAssertEqual(state.points.map(\.segment), [0,1,2,3,4,5])
        XCTAssertEqual(state.last24Hours.observedSeconds, 0)
        let after = try await history.record(sample(320), now:at(320))
        XCTAssertEqual(after.last24Hours.observedSeconds, 60)
        XCTAssertEqual(after.last24Hours.lostPercent, 0)
    }

    func testRepeatedUpdateWithDifferentPowerSourceBreaksSegment() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0), now:start)
        try await history.record(sample(30, ac:false, lag:30), now:at(30))
        let state = try await history.record(sample(60, ac:false), now:at(60))
        XCTAssertEqual(state.points.map(\.segment), [0,1])
        XCTAssertEqual(state.last24Hours.observedSeconds, 0)
    }

    func testSourceTimeHighChargePeakAndSignedChanges() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0, charging:true, temperature:31.1), now:start)
        try await history.record(sample(60, percent:82, temperature:35.6), now:at(60))
        try await history.record(sample(150, percent:82, ac:false), now:at(150))
        let state = try await history.record(sample(180, percent:79, ac:false, temperature:.nan), now:at(180))
        let day = try XCTUnwrap(state.days.first)
        XCTAssertEqual(day.acSeconds, 150)
        XCTAssertEqual(day.batterySeconds, 30)
        XCTAssertEqual(day.above80Seconds, 120)
        XCTAssertEqual(day.chargingSeconds, 60)
        XCTAssertEqual(day.maxTemperatureC, 35.6)
        XCTAssertTrue(day.maxTemperatureIsEstimate)
        XCTAssertEqual(day.observedSeconds, 180)
        XCTAssertEqual(day.gainedPercent, 2)
        XCTAssertEqual(day.lostPercent, 3)
        XCTAssertNil(state.points.last?.temperatureC)
    }

    func testLocalMidnightSplitsTimeAndRollingWindowClipsLeftEdge() async throws {
        var calendar = utc
        calendar.timeZone = TimeZone(secondsFromGMT: 9*3600)!
        let history = BatteryHistory(url:file, calendar:calendar)
        let midnight: Double = 15 * 3600
        try await history.record(sample(midnight - 40, percent:82, charging:true), now:at(midnight - 40))
        let state = try await history.record(sample(midnight + 20, percent:83), now:at(midnight + 20))
        XCTAssertEqual(state.days.map(\.observedSeconds), [40,20])
        XCTAssertEqual(state.days.map(\.above80Seconds), [40,20])
        XCTAssertEqual(state.days.map(\.gainedPercent), [0,1])
        let reopened = BatteryHistory(url:file, calendar:calendar)
        let clipped = try await reopened.snapshot(now:at(midnight + 86_400))
        XCTAssertEqual(clipped.points.count, 1)
        XCTAssertEqual(clipped.last24Hours.observedSeconds, 20)
        XCTAssertEqual(clipped.last24Hours.chargingSeconds, 20)
    }

    func testReopenDoesNotBridgeAnUnobservedSession() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0), now:start)
        try await history.record(sample(60), now:at(60))
        let reopened = BatteryHistory(url:file, calendar:utc)
        let state = try await reopened.record(sample(100, percent:90), now:at(100))
        XCTAssertEqual(state.detailCount, 3)
        XCTAssertEqual(state.last24Hours.observedSeconds, 60)
        XCTAssertEqual(state.last24Hours.gainedPercent, 0)
        XCTAssertEqual(state.points.map(\.segment), [0,0,1])
    }

    func testRetentionPrunesPartialBlocksAndDeletesEveryDetail() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        for t: Double in [0,60,3600,86400] {
            try await history.record(sample(t), now:at(t))
        }
        let week: Double = 7 * 86_400
        let clipped = try await history.snapshot(now:at(week+1))
        XCTAssertEqual(clipped.detailCount, 3)
        XCTAssertEqual(clipped.days.count, 2)
        let reopened = BatteryHistory(url:file, calendar:utc)
        let loaded = try await reopened.snapshot(now:at(week+1))
        XCTAssertEqual(loaded.detailCount, 3)
        let old = try await reopened.snapshot(now:at(90 * 86_400))
        XCTAssertEqual(old.detailCount, 0)
        XCTAssertEqual(old.days.map(\.date), [at(86_400)])
        try await reopened.clear()
        let cleared = try await reopened.snapshot(now:at(90 * 86_400))
        XCTAssertEqual(cleared.days.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.appendingPathExtension("parts").path))
    }

    func testCSVIncludesBothKindsAndNoFreeText() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        for t: Double in [0,60,3600] {
            try await history.record(sample(t, temperature:33.2), now:at(t))
        }
        let export = file.deletingLastPathComponent().appendingPathComponent("report.csv")
        try await history.exportCSV(to:export, now:at(3600))
        let text = try String(contentsOf:export, encoding:.utf8)
        let rows = text.split(whereSeparator: \.isNewline)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows.filter { $0.hasPrefix("summary,") }.count, 1)
        XCTAssertEqual(rows.filter { $0.hasPrefix("sample,") }.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.split(separator:",", omittingEmptySubsequences:false).count == 29 })
        XCTAssertTrue(rows[0].hasSuffix(",idle_ac_s,in_sixties_s,last_full_utc,external_connected,fully_charged,input_w,system_load_w,battery_w,adapter_w"))
        XCTAssertTrue(rows[1].hasSuffix(",60.0,0.0,,,,,,,"))
        XCTAssertTrue(rows[2].hasSuffix(",true,,,,,"))
        XCTAssertFalse(text.contains("private-test-field"))
        XCTAssertFalse(try String(contentsOf:file, encoding:.utf8).contains("private-test-field"))
        try await history.clear()
        XCTAssertTrue(FileManager.default.fileExists(atPath:export.path))
    }

    func testPowerFieldsSurviveSealingWithOlderPointsAndExportOnlyOnSamples() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0), now:start)
        let old = try String(contentsOf:file, encoding:.utf8)
        for key in ["inputWatts","systemLoadWatts","batteryWatts","adapterWatts"] {
            XCTAssertFalse(old.contains(key))
        }
        var measured = sample(60, amps:-100)
        measured.inputWatts = 32.125
        measured.systemLoadWatts = 33.325
        measured.batteryWatts = -1.2
        measured.adapterWatts = 65
        try await history.record(measured, now:at(60))
        try await history.record(sample(3600), now:at(3600))
        let reopened = BatteryHistory(url:file, calendar:utc)
        let snapshot = try await reopened.snapshot(now:at(3600))
        XCTAssertEqual(snapshot.points.map(\.inputWatts), [nil,32.125,nil])
        XCTAssertEqual(snapshot.points.map(\.systemLoadWatts), [nil,33.325,nil])
        XCTAssertEqual(snapshot.points.map(\.batteryWatts), [nil,-1.2,nil])
        XCTAssertEqual(snapshot.points.map(\.adapterWatts), [nil,65,nil])
        let export = file.deletingLastPathComponent().appendingPathComponent("power.csv")
        try await reopened.exportCSV(to:export, now:at(3600))
        let text = try String(contentsOf:export, encoding:.utf8)
        let rows = text.split(whereSeparator: \.isNewline)
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows[1].hasPrefix("summary,"))
        XCTAssertTrue(rows[1].hasSuffix(",,,,"))
        XCTAssertTrue(rows[2].hasSuffix(",,,,"))
        XCTAssertTrue(rows[3].hasSuffix(",32.125,33.325,-1.2,65"))
        XCTAssertTrue(rows[4].hasSuffix(",,,,"))
    }

    func testPowerBoundsKeepZerosAndSignedExtremesAndDropInvalidFields() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        let values: [(Double,Double,Double,Int)] = [
            (0,500,-500,1), (500,0,500,500), (0,0,0,65),
            (-0.01,500.01,-500.01,0), (500.01,-0.01,500.01,501),
            (.nan,.infinity,-.infinity,-1), (.infinity,-.infinity,.nan,Int.max),
            (33.25,.nan,-1.5,60)
        ]
        for (i,v) in values.enumerated() {
            var row = sample(Double(i*60))
            row.inputWatts = v.0
            row.systemLoadWatts = v.1
            row.batteryWatts = v.2
            row.adapterWatts = v.3
            try await history.record(row, now:row.date)
        }
        let reopened = BatteryHistory(url:file, calendar:utc)
        let result = try await reopened.snapshot(now:at(480))
        XCTAssertEqual(result.points.map(\.inputWatts), [0,500,0,nil,nil,nil,nil,33.25])
        XCTAssertEqual(result.points.map(\.systemLoadWatts), [500,0,0,nil,nil,nil,nil,nil])
        XCTAssertEqual(result.points.map(\.batteryWatts), [-500,500,0,nil,nil,nil,nil,-1.5])
        XCTAssertEqual(result.points.map(\.adapterWatts), [1,500,65,nil,nil,nil,nil,60])
    }

    func testCorruptHistoryIsNotSilentlyOverwritten() async throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(), withIntermediateDirectories:true)
        let invalid = Data("invalid".utf8)
        try invalid.write(to:file)
        let history = BatteryHistory(url:file, calendar:utc)
        do {
            try await history.record(sample(0), now:start)
            XCTFail("Malformed data was replaced")
        } catch { XCTAssertEqual(try Data(contentsOf:file), invalid) }
        try await history.clear()
        let fresh = try await history.record(sample(60), now:at(60))
        XCTAssertEqual(fresh.detailCount, 1)
    }

    func testDeskTimeAndSixtiesAreIndependent() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        let readings = [sample(0, percent:59), sample(60, percent:60),
                        sample(120, percent:69, charging:true), sample(180, percent:70),
                        sample(240, percent:70, amps:-15), sample(300, percent:63, ac:false),
                        sample(360, percent:63, ac:false)]
        for s in readings { try await history.record(s, now:s.date) }
        let result = try await history.snapshot(now:at(500))
        for summary in [result.last24Hours, try XCTUnwrap(result.days.first)] {
            XCTAssertEqual(summary.idleACSeconds, 60)
            XCTAssertEqual(summary.inSixtiesSeconds, 180)
            XCTAssertEqual(summary.observedSeconds, 360)
            XCTAssertNil(summary.lastFullAt)
        }
    }

    func testDeskTimeAcrossMidnightAndRollingBoundary() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(86360, percent:60), now:at(86360))
        let state = try await history.record(sample(86420, percent:69), now:at(86420))
        XCTAssertEqual(state.days.map(\.idleACSeconds), [40,20])
        XCTAssertEqual(state.days.map(\.inSixtiesSeconds), [40,20])
        let reopened = BatteryHistory(url:file, calendar:utc)
        let clipped = try await reopened.snapshot(now:at(172800))
        XCTAssertEqual(clipped.last24Hours.idleACSeconds, 20)
        XCTAssertEqual(clipped.last24Hours.inSixtiesSeconds, 20)
    }

    func testFullRequiresEverySignalAndIgnoresDuplicateOrStaleReadings() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        let unconfirmed = [sample(0, percent:99, full:true), sample(30, percent:100),
                           sample(60, percent:100, ac:false, full:true),
                           sample(90, percent:100, charging:true, full:true),
                           sample(120, percent:100, external:nil, full:true),
                           sample(150, percent:100, external:false, full:true),
                           sample(180, percent:100, full:false),
                           sample(210, percent:100, lag:30, full:true),
                           sample(240, percent:100, lag:181, full:true)]
        for s in unconfirmed {
            let state = try await history.record(s, now:s.date)
            XCTAssertNil(state.days.last?.lastFullAt)
            XCTAssertNil(state.last24Hours.lastFullAt)
        }
        try await history.record(sample(270, percent:100, full:true), now:at(270))
        let same = try await history.record(sample(290, percent:100, lag:20, full:true), now:at(290))
        XCTAssertEqual(same.last24Hours.lastFullAt, at(270))
        try await history.record(sample(330, percent:100, full:true), now:at(330))
        let reopened = BatteryHistory(url:file, calendar:utc)
        let week = try await reopened.snapshot(now:at(8 * 86_400))
        XCTAssertEqual(week.detailCount, 0)
        XCTAssertNil(week.last24Hours.lastFullAt)
        XCTAssertEqual(week.days.last?.lastFullAt, at(330))
        let expired = try await reopened.snapshot(now:at(90 * 86_400))
        XCTAssertTrue(expired.days.isEmpty)
    }

    func testContradictoryDuplicateAndSleepDoNotBridgeIdleTime() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0, percent:60), now:start)
        try await history.record(sample(30, percent:60, lag:30, amps:nil), now:at(30))
        try await history.record(sample(60, percent:60), now:at(60))
        try await history.record(nil, now:at(61))
        let separated = try await history.record(sample(120, percent:60), now:at(120))
        XCTAssertNil(separated.last24Hours.idleACSeconds)
        XCTAssertNil(separated.last24Hours.inSixtiesSeconds)
        let valid = try await history.record(sample(180, percent:60), now:at(180))
        XCTAssertEqual(valid.last24Hours.idleACSeconds, 60)
        XCTAssertEqual(valid.last24Hours.inSixtiesSeconds, 60)
        let missing = try await history.record(sample(240, percent:60, amps:nil), now:at(240))
        XCTAssertNil(missing.days.last?.idleACSeconds)
        XCTAssertEqual(missing.last24Hours.inSixtiesSeconds, 120)
    }

    func testLegacyDailyTotalsStayUnknownAndDetailsCanRecomputeSixties() async throws {
        let history = BatteryHistory(url:file, calendar:utc)
        try await history.record(sample(0, percent:65), now:start)
        try await history.record(sample(60, percent:65), now:at(60))
        let data = try Data(contentsOf:file)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        for key in ["days","active"] {
            var rows = try XCTUnwrap(legacy[key] as? [[String:Any]])
            for i in rows.indices {
                for field in ["idleACSeconds","inSixtiesSeconds","lastFullAt","externalConnected","fullyCharged"] {
                    rows[i].removeValue(forKey:field)
                }
            }
            legacy[key] = rows
        }
        try JSONSerialization.data(withJSONObject:legacy).write(to:file)
        let reopened = BatteryHistory(url:file, calendar:utc)
        try await reopened.record(sample(120,percent:65), now:at(120))
        let result = try await reopened.record(sample(180,percent:65), now:at(180))
        XCTAssertNil(result.days.first?.idleACSeconds)
        XCTAssertNil(result.days.first?.inSixtiesSeconds)
        XCTAssertNil(result.last24Hours.idleACSeconds)
        XCTAssertEqual(result.last24Hours.inSixtiesSeconds, 120)
        XCTAssertEqual(result.last24Hours.observedSeconds, 120)
    }
}
