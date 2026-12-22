// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A deliberately small allowlist. No device identifiers or app activity.
public struct HistoryPoint: Codable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let registryUpdatedAt: Date
    public let percent: Int
    public let onAC: Bool
    public let charging: Bool
    public fileprivate(set) var temperatureC: Double?
    public fileprivate(set) var temperatureIsEstimate: Bool
    public let temperatureIssue: TemperatureIssue?
    public let milliamps: Int?
    public let externalConnected: Bool?
    public let fullyCharged: Bool?
    public let inputWatts: Double?
    public let systemLoadWatts: Double?
    public let batteryWatts: Double?
    public let adapterWatts: Int?
    public let segment: Int
    // Older records do not distinguish a time gap from a sleep or restart.
    // Preserve their breaks. Only store an override when a chart spans multiple
    // accounting segments in the same uninterrupted recording.
    private let chartRun: Int?
    var graphSegment: Int { chartRun ?? segment }

    fileprivate init(_ sample: Sample, update: Date, segment: Int, chartRun: Int?) {
        date = sample.date
        registryUpdatedAt = update
        percent = sample.percent
        onAC = sample.onAC
        charging = sample.charging
        temperatureC = sample.temperatureC.flatMap { (-20...100).contains($0) ? $0 : nil }
        temperatureIssue = sample.temperatureIssue
        temperatureIsEstimate = temperatureC != nil && sample.temperatureIsEstimate
        milliamps = sample.milliamps
        externalConnected = sample.externalConnected
        fullyCharged = sample.fullyCharged
        // Use the reader's limits. A missing reading is distinct from zero,
        // and the battery's terminal power is signed.
        func watts(_ value: Double?, minimum: Double = 0) -> Double? {
            guard let value, value.isFinite, (minimum...500).contains(value) else { return nil }
            return value
        }
        inputWatts = watts(sample.inputWatts)
        systemLoadWatts = watts(sample.systemLoadWatts)
        batteryWatts = watts(sample.batteryWatts, minimum: -500)
        adapterWatts = sample.adapterWatts.flatMap { (1...500).contains($0) ? $0 : nil }
        self.segment = segment
        self.chartRun = chartRun == segment ? nil : chartRun
    }

    fileprivate var idleOnAC: Bool? {
        guard onAC && !charging else { return false }
        guard externalConnected == true, let milliamps else { return nil }
        return milliamps == 0
    }
}

public struct HistorySummary: Codable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public var observedSeconds: Double { acSeconds + batterySeconds }
    public private(set) var acSeconds = 0.0
    public private(set) var batterySeconds = 0.0
    public private(set) var above80Seconds = 0.0
    public private(set) var chargingSeconds = 0.0
    // Pre-0.5 daily aggregates omit these fields. Nil also distinguishes
    // a period without enough evidence from a measured zero.
    public private(set) var idleACSeconds: Double?
    public private(set) var inSixtiesSeconds: Double?
    public private(set) var lastFullAt: Date?
    public private(set) var maxTemperatureC: Double?
    public private(set) var maxTemperatureIsEstimate = false
    public private(set) var gainedPercent = 0
    public private(set) var lostPercent = 0

    // Left-hold the previous reading until another fresh observation arrives.
    // Do not extrapolate to the present. The upper end is exclusive.
    fileprivate mutating func addInterval(from point: HistoryPoint, to next: HistoryPoint, until end: Date) {
        let duration = end.timeIntervalSince(max(date, point.date))
        guard duration > 0 && duration <= 180 else { return }
        if observedSeconds == 0 {
            idleACSeconds = 0
            inSixtiesSeconds = 0
        }
        // Credit idle current only between two agreeing observations.
        // Without the connection or current fields a total would be misleading.
        if let old = point.idleOnAC, let new = next.idleOnAC {
            if old && new { idleACSeconds? += duration }
        } else {
            idleACSeconds = nil
        }
        if (60...69).contains(point.percent) { inSixtiesSeconds? += duration }
        if point.onAC { acSeconds += duration } else { batterySeconds += duration }
        if point.percent > 80 { above80Seconds += duration }
        if point.charging { chargingSeconds += duration }
    }

    fileprivate mutating func observe(_ point: HistoryPoint, from previous: HistoryPoint?) {
        // This is the most recent *observation*, not an inferred calibration.
        if point.percent == 100, point.fullyCharged == true, point.onAC,
           point.externalConnected == true, !point.charging {
            lastFullAt = point.date
        }
        if let t = point.temperatureC, t > (maxTemperatureC ?? -.infinity) {
            maxTemperatureC = t
            maxTemperatureIsEstimate = point.temperatureIsEstimate
        }
        guard let previous, point.segment == previous.segment else { return }
        addInterval(from: previous, to: point, until: point.date)
        // Attribute a step to the date on which it was first observed.
        gainedPercent += max(0, point.percent - previous.percent)
        lostPercent += max(0, previous.percent - point.percent)
    }
}

public struct HistorySnapshot: Sendable {
    public let points: [HistoryPoint]
    public let last24Hours: HistorySummary
    public let days: [HistorySummary]
    public let detailCount: Int
    public static let empty = HistorySnapshot(points: [], last24Hours: HistorySummary(date: .distantPast),
                                               days: [], detailCount: 0)
}

/// One writer per URL. The small atomic index contains daily totals and the
/// current hour. Completed hours are sealed once instead of rewriting a full
/// week of detail every minute. Nothing is scheduled or uploaded by this actor.
public actor BatteryHistory {
    private enum HistoryError: Error { case invalidTime }
    private struct Index: Codable {
        var version = 1
        var days: [HistorySummary] = []
        var sealed: [Int] = []
        var active: [HistoryPoint] = []
    }
    private let url: URL
    private let parts: URL
    private let calendar: Calendar
    private var index: Index?
    private var blocks: [Int: [HistoryPoint]] = [:]
    // A new process, nil reading or stale signal always breaks continuity.
    private var continuous = false

    public init(url: URL, calendar: Calendar = .current) {
        self.url = url
        self.parts = url.appendingPathExtension("parts")
        self.calendar = calendar
    }

    private func hour(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 3600))
    }

    private func file(_ key: Int) -> URL {
        parts.appendingPathComponent("hour-\(key).json")
    }

    private func save<T: Encodable>(_ value: T, at path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: path, options: .atomic)
    }

    private func commit(_ next: Index) throws {
        try save(next, at: url)
        index = next
    }

    // A crash between writing a block and committing its index must not
    // resurrect it. Likewise, finish pruning any orphaned blocks on reopen.
    private func removeOrphans(keeping keys: [Int]) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: parts.path) else { return }
        let live = Set(keys.map { file($0).lastPathComponent })
        for name in try manager.contentsOfDirectory(atPath: parts.path)
            where name.hasPrefix("hour-") && name.hasSuffix(".json") && !live.contains(name) {
            try manager.removeItem(at: parts.appendingPathComponent(name))
        }
    }

    private func load() throws -> Index {
        if let index { return index }
        let saved: Index
        do { saved = try JSONDecoder().decode(Index.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { saved = Index() }
        guard saved.version == 1, saved.sealed == Set(saved.sealed).sorted() else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try removeOrphans(keeping: saved.sealed)
        index = saved
        return saved
    }

    private func block(_ key: Int) throws -> [HistoryPoint] {
        if let cached = blocks[key] { return cached }
        let points = try JSONDecoder().decode([HistoryPoint].self, from: Data(contentsOf: file(key)))
        guard !points.isEmpty, points.allSatisfy({ hour($0.date) == key && (0...100).contains($0.percent) })
        else { throw CocoaError(.fileReadCorruptFile) }
        blocks[key] = points
        return points
    }

    private func retained(at now: Date) throws -> Index {
        guard now >= .distantPast, now <= .distantFuture,
              let firstDay = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now))
        else { throw HistoryError.invalidTime }
        var value = try load()
        let earliest = now.addingTimeInterval(-7 * 86_400)
        let cutoff = hour(earliest)
        let count = value.days.count + value.active.count + value.sealed.count
        value.days.removeAll { $0.date < firstDay }
        value.active.removeAll { $0.date < earliest }
        value.sealed.removeAll { $0 < cutoff }
        if value.sealed.first == cutoff {
            let archived = try block(cutoff)
            let remaining = archived.filter { $0.date >= earliest }
            if remaining.isEmpty { value.sealed.removeFirst() }
            else if remaining.count < archived.count {
                try save(remaining, at: file(cutoff))
                blocks[cutoff] = remaining
            }
        }
        if value.days.count + value.active.count + value.sealed.count != count {
            let changed = index?.sealed != value.sealed
            try commit(value)
            if changed {
                blocks = blocks.filter { value.sealed.contains($0.key) }
                try removeOrphans(keeping: value.sealed)
            }
        }
        return value
    }

    /// Pass nil on sleep, measurement failure, or when the user pauses logging.
    @discardableResult
    public func record(_ sample: Sample?, now: Date = Date()) throws -> HistorySnapshot {
        var state = try retained(at: now)
        guard let sample, (0...100).contains(sample.percent), sample.date <= now,
              let update = sample.registryUpdatedAt, sample.registryIsFresh(at: sample.date),
              sample.registryIsFresh(at: now), sample.onAC || !sample.charging else {
            continuous = false
            return try view(state, at: now)
        }
        let prior = state.active.last
        var segment = prior?.segment ?? 0
        var chartRun: Int?
        if let prior {
            let delta = update.timeIntervalSince(prior.registryUpdatedAt)
            let elapsed = sample.date.timeIntervalSince(prior.date)
            guard delta > 0, elapsed > 0 else {
                if delta < 0 || elapsed < 0 || prior.percent != sample.percent ||
                    prior.onAC != sample.onAC || prior.charging != sample.charging ||
                    prior.externalConnected != sample.externalConnected ||
                    prior.milliamps != sample.milliamps || prior.fullyCharged != sample.fullyCharged {
                    continuous = false
                } else if continuous, delta == 0, elapsed > 0, prior.temperatureC == nil,
                          let t = sample.temperatureC, (-20...100).contains(t),
                          let day = state.days.indices.last, calendar.isDate(prior.date, inSameDayAs: sample.date) {
                    // Same hardware update, same power state. Keep original date
                    // and interval accounting, never overwrite an existing value.
                    var repaired = prior
                    repaired.temperatureC = t
                    repaired.temperatureIsEstimate = sample.temperatureIsEstimate
                    state.active[state.active.count - 1] = repaired
                    state.days[day].observe(repaired, from: nil)
                    try commit(state)
                }
                return try view(state, at: now)
            }
            if !continuous || elapsed > 180 || delta > 180 { segment += 1 }
            if continuous && PowerTimeline.canJoin(updateGap: delta, observedGap: elapsed) {
                chartRun = prior.graphSegment
            }
            if hour(prior.date) != hour(sample.date) {
                let key = hour(prior.date)
                try save(state.active, at: file(key))
                blocks[key] = state.active
                state.sealed.append(key)
                state.active = []
            }
        }
        let point = HistoryPoint(sample, update: update, segment: segment, chartRun: chartRun)
        let day = calendar.startOfDay(for: point.date)
        if state.days.last?.date != day {
            if let prior, prior.segment == point.segment, prior.date < day,
               state.days.last?.date == calendar.startOfDay(for: prior.date) {
                state.days[state.days.count - 1].addInterval(from: prior, to: point, until: day)
            }
            state.days.append(HistorySummary(date: day))
            if state.days.count > 90 { state.days.removeFirst() }
        }
        state.days[state.days.count - 1].observe(point, from: prior)
        state.active.append(point)
        try commit(state)
        continuous = true
        return try view(state, at: now)
    }

    private func view(_ state: Index, at now: Date) throws -> HistorySnapshot {
        let start = now.addingTimeInterval(-86_400)
        var summary = HistorySummary(date: start)
        var points = [HistoryPoint]()
        var previous: HistoryPoint?
        var count = 0
        func visit(_ rows: [HistoryPoint]) {
            count += rows.count
            if let last = rows.last, last.date < start { previous = last; return }
            for row in rows where row.date <= now {
                if row.date >= start {
                    summary.observe(row, from: previous)
                    points.append(row)
                }
                previous = row
            }
        }
        for key in state.sealed { visit(try block(key)) }
        visit(state.active)
        return HistorySnapshot(points: points, last24Hours: summary,
                               days: state.days.filter { $0.date <= now }, detailCount: count)
    }

    public func snapshot(now: Date = Date()) throws -> HistorySnapshot {
        try view(retained(at: now), at: now)
    }

    public func clear() throws {
        continuous = false
        index = nil
        blocks.removeAll()
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        try removeOrphans(keeping: [])
        if manager.fileExists(atPath: parts.path), try manager.contentsOfDirectory(atPath: parts.path).isEmpty {
            try manager.removeItem(at: parts)
        }
    }

    /// A UTF-8 BOM helps spreadsheet apps. No free text from IOKit is exported.
    public func exportCSV(to destination: URL, now: Date = Date()) throws {
        guard destination.standardizedFileURL != url.standardizedFileURL,
              !destination.standardizedFileURL.path.hasPrefix(parts.standardizedFileURL.path + "/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let state = try retained(at: now)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.calendar = calendar
        local.timeZone = calendar.timeZone
        local.dateFormat = "yyyy-MM-dd"
        let fields = ["kind","local_day","time_utc","registry_utc","segment","percent","on_ac",
                      "charging","milliamps","temperature_c","temperature_estimate","observed_s",
                      "ac_s","battery_s","above_80_s","charging_s","max_temperature_c",
                      "peak_estimate","gained_pp","lost_pp","idle_ac_s","in_sixties_s",
                      "last_full_utc","external_connected","fully_charged",
                      "input_w","system_load_w","battery_w","adapter_w"]
        var csv = "\u{feff}" + fields.joined(separator: ",") + "\r\n"
        func decimal(_ number: Double?) -> String { number.map { String($0) } ?? "" }
        for d in state.days where d.date <= now {
            let header = ["summary", local.string(from: d.date), stamp.string(from: d.date)]
            let totals = [d.observedSeconds,d.acSeconds,d.batterySeconds,d.above80Seconds,d.chargingSeconds]
            let end = [decimal(d.maxTemperatureC), d.maxTemperatureC == nil ? "" : String(d.maxTemperatureIsEstimate),
                       String(d.gainedPercent), String(d.lostPercent),
                       decimal(d.idleACSeconds), decimal(d.inSixtiesSeconds),
                       d.lastFullAt.map { stamp.string(from: $0) } ?? "", "", ""]
            var row = header + Array(repeating: "", count: 8) + totals.map { String($0) } + end
            row.append(contentsOf: Array(repeating: "", count: 4))
            csv += row.joined(separator: ",") + "\r\n"
        }
        func write(_ rows: [HistoryPoint]) {
            for point in rows where point.date <= now {
                let values = ["sample", local.string(from: point.date), stamp.string(from: point.date),
                    stamp.string(from: point.registryUpdatedAt), String(point.segment), String(point.percent),
                    String(point.onAC), String(point.charging), point.milliamps.map { String($0) } ?? "",
                    decimal(point.temperatureC), point.temperatureC == nil ? "" : String(point.temperatureIsEstimate)]
                let flags = [point.externalConnected.map { String($0) } ?? "",
                             point.fullyCharged.map { String($0) } ?? ""]
                let watts = [decimal(point.inputWatts), decimal(point.systemLoadWatts),
                             decimal(point.batteryWatts), point.adapterWatts.map { String($0) } ?? ""]
                let row = values + Array(repeating: "", count: 12) + flags + watts
                csv += row.joined(separator: ",") + "\r\n"
            }
        }
        for key in state.sealed { write(try block(key)) }
        write(state.active)
        try Data(csv.utf8).write(to: destination, options: .atomic)
    }
}
