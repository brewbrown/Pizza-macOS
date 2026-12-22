// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One observational AC hold trial around a selected target. This cannot prove which controller
/// set a limit or whether a power transition occurred between measurements.
public struct HoldAssessment: Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case failed, inconclusive, consistent
    }
    private let assessedTarget: Int?
    /// Legacy reports did not record the target and always tested 60%.
    public var target: Int { assessedTarget ?? 60 }
    private enum CodingKeys: String, CodingKey {
        case assessedTarget = "target", status, reasons, validSeconds, coverage, uniqueUpdates
    }
    public let status: Status
    public let reasons: [String]
    public let validSeconds: Double
    public let coverage: Double
    public let uniqueUpdates: Int

    /// Start a capture at the target. Ignore the first ten minutes and score
    /// the next hour, never sliding the window to find a better outcome.
    /// True means an intentional power switch is known, false confirms its
    /// absence independently of this trace, nil means it has not been checked.
    public static func evaluate(_ samples: [Sample], adapterSwitching: Bool? = nil, target: Int = 60) -> Self {
        var trial = Trial(target:target)
        guard let range = Care.trialRange(for:target) else {
            trial.unknown.insert("invalidTarget")
            return trial.result()
        }
        if adapterSwitching == true { trial.failures.insert("adapterSwitching") }
        if adapterSwitching == nil { trial.unknown.insert("adapterSwitchingUnverified") }
        guard let first = samples.first, let last = samples.last else {
            trial.unknown.insert("emptyCapture")
            return trial.result()
        }
        guard samples.allSatisfy({ $0.date.timeIntervalSince1970.isFinite }),
              zip(samples, samples.dropFirst()).allSatisfy({ $0.date < $1.date }) else {
            trial.unknown.insert("invalidCaptureOrder")
            return trial.result()
        }
        let start = first.date.addingTimeInterval(600)
        let end = start.addingTimeInterval(3600)
        if last.date < end { trial.unknown.insert("incompleteCapture") }
        for row in samples where row.date >= start && row.date <= end {
            trial.record(row, start: start, range: range)
        }
        return trial.result()
    }

    private struct Trial {
        let target: Int
        var failures = Set<String>()
        var unknown = Set<String>()
        var excluded = Set<String>()
        var seconds = 0.0
        var lastUpdate: Date?
        var lastObservation: Date?
        var updates = 0
        var previous: Sample?
        var cycle = Reversals()
        var idleAnchor: Int?

        mutating func gap(_ cause: String) {
            excluded.insert(cause)
            previous = nil
            cycle = Reversals()
            idleAnchor = nil
        }

        mutating func record(_ row: Sample, start: Date, range: ClosedRange<Int>) {
            defer { lastObservation = row.date }
            if let lastObservation, row.date.timeIntervalSince(lastObservation) > 180 {
                gap("observationGap")
            }
            // These IOPS observations are independent of the registry clock.
            // A stale pack sample cannot erase a directly observed excursion.
            if !row.onAC { failures.insert("batteryPowerObserved") }
            guard (0...100).contains(row.percent) else { gap("invalidPercentage"); return }
            if !range.contains(row.percent) { failures.insert("outside\(range.lowerBound)to\(range.upperBound)") }
            guard let update = row.registryUpdatedAt, update >= start,
                  row.registryIsFresh(at: row.date) else {
                gap("missingOrStaleUpdate")
                return
            }
            if let lastUpdate, update < lastUpdate {
                gap("reversedUpdate")
                return
            }

            // Polling the same registry snapshot repeatedly does not extend
            // coverage. Still respect contradictory IOPS readings in between.
            let duplicate = update == lastUpdate
            if !duplicate { updates += 1 }
            lastUpdate = update
            guard row.onAC, row.externalConnected == true,
                  let count = row.rawCurrent, let maxCount = row.rawMax,
                  maxCount > 0, (0...maxCount).contains(count) else {
                gap("incompletePowerOrCapacity")
                return
            }
            if let previous, row.rawCapacitySource != previous.rawCapacitySource {
                gap("capacitySourceChanged")
            }
            if duplicate {
                if let previous, row.rawCurrent != previous.rawCurrent || row.rawMax != previous.rawMax ||
                    row.milliamps != previous.milliamps || row.percent != previous.percent ||
                    row.charging != previous.charging {
                    gap("contradictoryDuplicate")
                }
                return
            }
            if let previous, let earlier = previous.registryUpdatedAt,
               update.timeIntervalSince(earlier) > 180 || row.date.timeIntervalSince(previous.date) > 180 {
                gap("updateGap")
            }
            // Use absolute capacity counts, not ratios that could change
            // solely because the reported full capacity was recalculated.
            if cycle.observe(count: count, maximum: maxCount) {
                failures.insert("repeatedCapacityReversals")
            }
            defer { previous = row }
            guard let previous, let earlier = previous.registryUpdatedAt else { return }
            guard !row.charging, !previous.charging else {
                idleAnchor = nil
                excluded.insert("charging")
                return
            }
            // Never infer charge direction from an uncalibrated sign. For this
            // prototype only the observed 0 mA idle baseline is eligible.
            guard row.milliamps == 0, previous.milliamps == 0 else {
                idleAnchor = nil
                excluded.insert("currentUnverified")
                return
            }
            guard let old = previous.rawCurrent, previous.percent == row.percent else {
                idleAnchor = nil
                excluded.insert("capacityChanged")
                return
            }
            // Apply the same half-percent tolerance across one uninterrupted
            // idle period. Small steps can otherwise mask a large net drift.
            let anchor = idleAnchor ?? old
            idleAnchor = anchor
            let tolerance = 0.005 * Double(maxCount)
            guard Double(abs(count - anchor)) < tolerance else {
                unknown.insert("cumulativeCapacityDrift")
                return
            }
            guard Double(abs(count - old)) < tolerance else {
                excluded.insert("capacityChanged")
                return
            }
            seconds += update.timeIntervalSince(earlier)
        }

        func result() -> HoldAssessment {
            let valid = min(3600, max(0, seconds))
            var blockers = unknown
            if valid < 3420 { blockers.insert("coverageBelow95Percent") }
            let status: Status = !failures.isEmpty ? .failed : blockers.isEmpty ? .consistent : .inconclusive
            return HoldAssessment(assessedTarget: target, status: status,
                                  reasons: failures.sorted() + blockers.sorted() + excluded.sorted(),
                                  validSeconds: valid, coverage: valid / 3600, uniqueUpdates: updates)
        }
    }

    /// Four alternating legs of at least 0.75% of full capacity are evidence
    /// against a fixed hold. This does not identify the cause of the changes.
    private struct Reversals {
        var pivot: Double?
        var direction = 0
        var legs = 0
        mutating func observe(count: Int, maximum: Int) -> Bool {
            let current = Double(count)
            guard let prior = pivot else { pivot = current; return false }
            let delta = current - prior
            let sign = delta > 0 ? 1 : -1
            if direction == sign {
                pivot = current
            } else if abs(delta) >= 0.0075 * Double(maximum) {
                pivot = current
                direction = sign
                legs += 1
            }
            return legs >= 4
        }
    }
}
