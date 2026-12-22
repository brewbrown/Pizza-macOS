// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Tracks macOS system pressure separately from the pack temperature estimate.
public struct HeatGuard: Sendable {
    public enum State: String, Sendable { case normal, warm, serious, critical, cooling, unknown }
    public private(set) var state: State = .unknown
    private var until: TimeInterval?
    public init() {}
    public var blocked: Bool { ![.normal, .warm].contains(state) }
    public mutating func update(_ thermal: ProcessInfo.ThermalState, uptime: TimeInterval) {
        guard uptime.isFinite, uptime >= 0 else { state = .unknown; return }
        switch thermal {
        case .critical, .serious:
            state = thermal == .critical ? .critical : .serious
            until = uptime + 300
        case .nominal, .fair:
            if let until, uptime < until { state = .cooling }
            else { until = nil; state = thermal == .fair ? .warm : .normal }
        @unknown default: state = .unknown
        }
    }
}

public enum Care {
    public static func needsLongObservationLowBatteryAlert(_ sample: Sample) -> Bool {
        (0...30).contains(sample.percent) &&
        !(sample.charging && (sample.milliamps ?? 0) > 0)
    }

    public enum End: String, Sendable {
        case full = "완충 확인"
        case disconnected = "전원 분리"
        case expired = "예약 만료"
        case heat = "시스템 발열"
    }
    public static func endReason(sample: Sample?, now: Date, deadline: Date,
                                 heat: HeatGuard.State, conflict: Bool) -> End? {
        if now >= deadline { return .expired }
        if heat == .critical || heat == .serious { return .heat }
        guard !conflict, let s = sample, s.registryIsFresh(at:now),
              (0...180).contains(now.timeIntervalSince(s.date)) else { return nil }
        if !s.onAC && s.externalConnected == false && !s.charging { return .disconnected }
        if s.percent == 100 && !s.charging && s.fullyCharged == true { return .full }
        return nil
    }

    public enum Pattern: Equatable, Sendable {
        case learning, plugged(Int), mobile(Int), mixed(Int)
    }
    /// A transparent local heuristic, never an automatic change of policy.
    public static func pattern(_ summaries: [HistorySummary]) -> Pattern {
        let days = summaries.suffix(7).filter { $0.observedSeconds >= 3600 }
        let seconds = days.reduce(0.0) { $0 + $1.observedSeconds }
        guard days.count >= 3, seconds >= 12 * 3600 else { return .learning }
        let ac = days.reduce(0.0) { $0 + $1.acSeconds }
        let ratio = ac / seconds
        let percent = Int((ratio * 100).rounded())
        if ratio >= 0.8 { return .plugged(percent) }
        if ratio < 0.4 { return .mobile(percent) }
        return .mixed(percent)
    }
    /// Observation and file compatibility include targets retired from new requests.
    public static let trialTargets = LimitCatalog.recordedTrialLevels
    static func trialRange(for target:Int) -> ClosedRange<Int>? {
        guard trialTargets.contains(target) else { return nil }
        return (target - 2)...(target + 2)
    }
    public static func trialBlock(sample: Sample?, now: Date, capable: Bool, manual: Int?,
                                  heat: Bool, conflict: Bool, hasReceipt: Bool,
                                  target: Int = 60, allowDescent: Bool = false) -> String? {
        if let manual, (40...75).contains(manual) {
            return tr("현재 수동 한도는 \(manual)%입니다. 실제 유지 여부는 따로 관측합니다. 목표를 바꾸려면 먼저 기존 한도를 복원하세요.")
        }
        guard LimitCatalog.trialLevels.contains(target) else { return tr("새 실험 목표는 50~75%에서 5% 단위로 설정하세요.") }
        guard capable, let manual else { return tr("한도를 조회해 이 Mac의 실험 조건을 확인하세요.") }
        guard !hasReceipt, manual == 80 else { return tr("기존 변경을 복원하고 수동 한도가 80%일 때 실험할 수 있습니다.") }
        guard !heat && !conflict else { return tr("발열·측정 불일치 또는 다른 충전 앱이 감지돼 대기합니다.") }
        guard let s = sample, s.registryIsFresh(at:now), s.registryIsFresh(at:s.date),
              (0...180).contains(now.timeIntervalSince(s.date)), (0...100).contains(s.percent)
        else { return tr("최근 측정값이 필요합니다.") }
        guard s.percent >= 20 else { return tr("잔량이 20% 이상일 때 실험할 수 있습니다.") }
        if allowDescent {
            guard s.percent > target else { return tr("이미 \(target)% 이하입니다. 방전 없이 한도를 요청하세요.") }
        } else if s.percent > target {
            return tr("지금은 \(s.percent)%입니다. 자연 사용으로 \(target)% 이하가 될 때까지 충전 한도를 바꾸지 않습니다.")
        }
        guard s.onAC, s.externalConnected == true else { return tr("외부 전원을 연결하고 한도를 다시 확인하세요.") }
        return nil
    }
}

/// A display-only live trial, held in memory. Missing data cannot be counted
/// as successful hold time. No persistent history or adapter control required.
public struct HoldSession: Sendable {
    public private(set) var rows: [Sample] = []
    public private(set) var finished = false
    public private(set) var interrupted = false
    public let target: Int
    public init(target: Int = 60) { self.target = target }
    public var started: Bool { !rows.isEmpty }
    public var elapsed: Double {
        guard let a = rows.first, let b = rows.last else { return 0 }
        return max(0, b.date.timeIntervalSince(a.date))
    }
    public var assessment: HoldAssessment {
        HoldAssessment.evaluate(rows, adapterSwitching: nil, target: target)
    }
    public mutating func interrupt() {
        if started && !finished { interrupted = true; finished = true }
    }
    public mutating func accept(_ row: Sample) {
        if finished { return }
        if let first = rows.first, let previous = rows.last {
            guard row.date > previous.date else { return }
            let offset = row.date.timeIntervalSince(first.date)
            // Even a repeated snapshot can be the first scored observation
            // after warm-up, or mark the end of the capture.
            if row.date.timeIntervalSince(previous.date) < 10, offset < 4200,
               !(elapsed < 600 && offset >= 600), row.repeatsHoldReading(previous) { return }
        } else {
            guard Care.trialRange(for:target)?.contains(row.percent) == true, row.onAC, row.externalConnected == true,
                  row.registryIsFresh(at:row.date) else { return }
        }
        rows.append(row)
        if elapsed >= 4200 || rows.count >= 1500 { finished = true }
    }
}

private extension Sample {
    /// A missing value may not conflict with a known value, but the transition
    /// must reach HoldAssessment so coverage cannot bridge the gap.
    func repeatsHoldReading(_ previous: Sample) -> Bool {
        registryUpdatedAt == previous.registryUpdatedAt &&
        registryIsFresh(at: date) == previous.registryIsFresh(at: previous.date) &&
        percent == previous.percent && onAC == previous.onAC &&
        charging == previous.charging && externalConnected == previous.externalConnected &&
        milliamps == previous.milliamps && millivolts == previous.millivolts &&
        rawCurrent == previous.rawCurrent && rawMax == previous.rawMax &&
        rawCapacitySource == previous.rawCapacitySource &&
        adapterWatts == previous.adapterWatts && systemLoadWatts == previous.systemLoadWatts &&
        inputWatts == previous.inputWatts && batteryWatts == previous.batteryWatts &&
        fullyCharged == previous.fullyCharged && cycles == previous.cycles &&
        temperatureC == previous.temperatureC && temperatureSource == previous.temperatureSource
    }
}
