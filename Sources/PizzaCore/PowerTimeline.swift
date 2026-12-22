// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The horizontal axis and identity use the battery update, not the polling time.
public struct PowerPoint: Identifiable, Sendable {
    public var id: Date { date }
    public let date: Date
    public fileprivate(set) var segment: Int
    public let percent: Int
    public let inputWatts: Double?
    public let systemLoadWatts: Double?
    public let batteryWatts: Double?
    public fileprivate(set) var temperatureC: Double?
    public let onAC: Bool
    public let charging: Bool
    public let milliamps: Int?
    fileprivate let observed: Date
    fileprivate let attached: Bool?

    fileprivate init(date: Date, observed: Date, segment: Int, percent: Int,
                     input: Double?, load: Double?, battery: Double?, temperature: Double?,
                     ac: Bool, attached: Bool?, charging: Bool, current: Int?) {
        self.date = date
        self.observed = observed
        self.segment = segment
        self.percent = percent
        func checked(_ value: Double?, _ range: ClosedRange<Double>) -> Double? {
            guard let value, value.isFinite, range.contains(value) else { return nil }
            return value
        }
        inputWatts = checked(input, 0...500)
        systemLoadWatts = checked(load, 0...500)
        batteryWatts = checked(battery, -500...500)
        temperatureC = checked(temperature, -20...100)
        onAC = ac
        self.attached = attached
        self.charging = charging
        milliamps = current.flatMap { (-40_000...40_000).contains($0) ? $0 : nil }
    }

    fileprivate var valid: Bool {
        (0...100).contains(percent) && (0...180).contains(observed.timeIntervalSince(date)) &&
            !(onAC && attached == false) && !(charging && (!onAC || (milliamps ?? 0) < 0))
    }

    fileprivate func sameSignals(as old: Self) -> Bool {
        // Require consistent signals only when merging the same hardware update.
        onAC == old.onAC && charging == old.charging && attached == old.attached &&
            (inputWatts == nil) == (old.inputWatts == nil) &&
            (systemLoadWatts == nil) == (old.systemLoadWatts == nil) &&
            (batteryWatts == nil) == (old.batteryWatts == nil) &&
            (temperatureC == nil) == (old.temperatureC == nil) &&
            (milliamps == nil) == (old.milliamps == nil)
    }

    fileprivate func follows(_ old: Self) -> Bool {
        let updateGap = date.timeIntervalSince(old.date)
        let observedGap = observed.timeIntervalSince(old.observed)
        // A change in current direction is data. Each trace handles its own missing fields.
        return PowerTimeline.canJoin(updateGap: updateGap, observedGap: observedGap)
    }
}

/// Session data never leaves memory. A recording may overlap any part of it.
public struct PowerTimeline: Sendable {
    // Stable monitoring runs every five minutes. Allow a minute of timer and sensor skew.
    // This only connects chart points. Freshness and time accounting stay independent.
    static func canJoin(updateGap: TimeInterval, observedGap: TimeInterval) -> Bool {
        let maximum: TimeInterval = 6 * 60
        return updateGap > 0 && updateGap <= maximum && observedGap > 0 && observedGap <= maximum
    }

    private var live: [PowerPoint] = []
    private var prior: Sample?
    private static let window: Double = 86_400
    public init() {}

    public mutating func interrupt() { prior = nil }

    public mutating func append(_ sample: Sample?, now: Date, conflict: Bool = false) {
        guard now.timeIntervalSinceReferenceDate.isFinite else { interrupt(); return }
        let start = now.addingTimeInterval(-Self.window)
        if let first = live.first, first.date < start {
            live.removeFirst(live.prefix(while: { $0.date < start }).count)
            if live.isEmpty { interrupt() }
        }
        guard !conflict, let sample, let date = sample.registryUpdatedAt,
              sample.date <= now, sample.registryIsFresh(at:now) else { interrupt(); return }
        var row = PowerPoint(date:date, observed:sample.date, segment:0, percent:sample.percent,
                             input:sample.inputWatts, load:sample.systemLoadWatts,
                             battery:sample.batteryWatts, temperature:sample.temperatureC,
                             ac:sample.onAC, attached:sample.externalConnected,
                             charging:sample.charging, current:sample.milliamps)
        guard row.valid else { interrupt(); return }
        if let last = live.last {
            if date == last.date {
                if let prior, last.temperatureC == nil, let t = row.temperatureC,
                   row.observed > last.observed, row.percent == last.percent,
                   row.milliamps == last.milliamps, !sample.conflicts(with:prior),
                   sample.fullyCharged == prior.fullyCharged {
                    var repaired = last
                    repaired.temperatureC = t
                    if row.sameSignals(as:repaired) {
                        live[live.count - 1] = repaired
                        return
                    }
                }
                if !row.sameSignals(as:last) || row.percent != last.percent ||
                   row.milliamps != last.milliamps || row.observed < last.observed ||
                   prior.map({ sample.conflicts(with:$0) }) == true { interrupt() }
                return
            }
            guard date > last.date, row.observed > last.observed else { interrupt(); return }
            let continuous = prior.map { !sample.conflicts(with:$0) } == true && row.follows(last)
            row.segment = last.segment + (continuous ? 0 : 1)
        }
        live.append(row)
        prior = sample
        // AppleSmartBattery uses whole seconds. Bound even a malformed, faster stream.
        if live.count > 86_401 { live.removeFirst() }
    }

    private struct Entry {
        var point: PowerPoint
        var savedSegment: Int?
        var liveSegment: Int?
    }

    public func points(since: Date, now: Date, history: [HistoryPoint]) -> [PowerPoint] {
        guard since <= now, now.timeIntervalSinceReferenceDate.isFinite else { return [] }
        let start = max(since, now.addingTimeInterval(-Self.window))
        var merged = [Date:Entry]()
        for h in history where h.registryUpdatedAt >= start && h.registryUpdatedAt <= now && h.date <= now {
            let row = PowerPoint(date:h.registryUpdatedAt, observed:h.date, segment:h.graphSegment,
                                 percent:h.percent, input:h.inputWatts, load:h.systemLoadWatts,
                                 battery:h.batteryWatts, temperature:h.temperatureC, ac:h.onAC,
                                 attached:h.externalConnected, charging:h.charging, current:h.milliamps)
            merged[row.date] = Entry(point:row, savedSegment:h.graphSegment)
        }
        for row in live where row.date >= start && row.date <= now && row.observed <= now {
            let saved = merged[row.date]?.savedSegment
            merged[row.date] = Entry(point:row, savedSegment:saved, liveSegment:row.segment)
        }
        var result: [PowerPoint] = []
        result.reserveCapacity(merged.count)
        var previous: Entry?
        var segment = 0
        for entry in merged.values.sorted(by: { $0.point.date < $1.point.date }) {
            var row = entry.point
            guard row.valid else { previous = nil; continue }
            if let old = previous {
                // An overlapping sample provides a join. With no common source
                // there is no evidence that an app restart or sleep was observed.
                let livePair = old.liveSegment != nil && entry.liveSegment != nil
                let savedPair = old.savedSegment != nil && entry.savedSegment != nil
                if (!livePair && !savedPair) || (livePair && old.liveSegment != entry.liveSegment) ||
                   (savedPair && old.savedSegment != entry.savedSegment) || !row.follows(old.point) {
                    segment += 1
                }
            } else if !result.isEmpty { segment += 1 }
            row.segment = segment
            result.append(row)
            previous = entry
        }
        return result
    }
}
