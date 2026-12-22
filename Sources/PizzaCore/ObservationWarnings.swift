// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Read-only experiment warnings. None of these values authorize a power change.
public enum ObservationWarning: String, CaseIterable, Sendable {
    case critical, serious, warmPack, undercharge, limit, telemetry, log

    public var title: String {
        switch self {
        case .critical: tr("macOS가 시스템 열 상태를 위험으로 보고했습니다. 고부하 작업을 멈추고 맥을 식혀 주세요.")
        case .serious: tr("macOS가 높은 시스템 열 상태를 보고했습니다. 무거운 작업을 줄이고 통풍을 확인하세요.")
        case .warmPack: tr("배터리 추정 온도가 40°C 이상인 상태로 5분 이상 지속됐습니다. 실험 조건을 벗어났습니다. 작업 부하와 통풍을 확인하세요.")
        case .undercharge: tr("어댑터 연결 후 5분 이상 목표보다 10%p 이상 낮은 상태에서 충전이 확인되지 않습니다. 전원과 한도를 확인하세요.")
        case .limit: tr("5분 이상 설정한 목표와 한도 조회 결과 또는 잔량이 맞지 않습니다. 충전 한도 화면에서 실제 값을 확인하세요.")
        case .telemetry: tr("5분 이상 배터리 또는 한도 정보를 확인할 수 없습니다. 관측 결과를 신뢰하기 어렵습니다.")
        case .log: tr("관측 기록을 저장할 수 없습니다. 디스크 여유 공간과 저장 권한을 확인하세요.")
        }
    }

    public var isThermal: Bool { self == .critical || self == .serious }
}

public struct ObservationWatch: Sendable {
    private var started: [ObservationWarning: TimeInterval] = [:]
    private var last: TimeInterval?
    private var session: UUID?
    private var reachedTarget = false
    private var abnormalSince:TimeInterval?
    private var abnormalCharging:Bool?
    public private(set) var recoveryDue=false
    public var checkPending:Bool { !started.isEmpty || abnormalSince != nil }
    public init() {}

    /// Never count a sleep interval or a long sampling gap as continuous evidence.
    public mutating func interrupt() { started.removeAll(); last = nil; abnormalSince=nil; abnormalCharging=nil; recoveryDue=false }

    public mutating func evaluate(id: UUID, uptime: TimeInterval, heat: HeatGuard.State,
                                  row: Sample?, manual: Int?, registration: PowerRegistration,
                                  override: FullRequest, managing50: Bool = true, target:Int = 50) -> Set<ObservationWarning> {
        var active = Set<ObservationWarning>()
        if heat == .critical { active.insert(.critical) }
        if heat == .serious { active.insert(.serious) }
        guard uptime.isFinite, uptime >= 0 else { interrupt(); return active }
        if session != id || last.map({ !(0...90).contains(uptime - $0) }) == true { interrupt() }
        if session != id { reachedTarget = false }
        session = id
        // A new trial may start at 80% and descend with AC connected.
        if let row, row.percent <= target+2 { reachedTarget = true }
        last = uptime
        var pending = Set<ObservationWarning>()
        if let row, let t = row.temperatureC, t.isFinite, (40...100).contains(t) {
            // The experiment uses 40°C as its entry ceiling, not a hardware safety limit.
            pending.insert(.warmPack)
        }
        if row == nil || row?.externalConnected == nil || row?.milliamps == nil {
            pending.insert(.telemetry)
        }
        if managing50, LimitCatalog.trialLevels.contains(target), let row, row.externalConnected == true, override != .requested {
            if override == .unknown || manual == nil || registration == .unknown {
                pending.insert(.telemetry)
            }
            if override == .notObserved && row.percent <= target-10 && !row.charging && (row.milliamps ?? 1) <= 0 {
                pending.insert(.undercharge)
            }
            // A published temporary full charge takes precedence over the test.
            if override == .notObserved &&
                (manual.map { $0 != target } == true ||
                 (registration != .unknown && registration != .limit(target)) ||
                 (row.percent > target+2 && (reachedTarget || row.charging))) {
                pending.insert(.limit)
            }
        }
        // A warning can also mean a stale or externally changed limit.
        // Only consecutive samples of the same physical fault permit recovery.
        let input=SessionInput(time:row?.date ?? Date(),uptime:uptime,sample:row,
            registration:registration,full:override,normal:heat == .normal,available:managing50,value:manual)
        if let row, input.permitsSafetyRestore(target:target) {
            if abnormalCharging != row.charging { abnormalSince=uptime }
            abnormalCharging=row.charging
            recoveryDue=uptime - (abnormalSince ?? uptime) >= 300
        } else {
            abnormalSince=nil
            abnormalCharging=nil
            recoveryDue=false
        }
        started = started.filter { pending.contains($0.key) }
        for warning in pending {
            if started[warning] == nil { started[warning] = uptime }
            if uptime - (started[warning] ?? uptime) >= 300 { active.insert(warning) }
        }
        return active
    }
}
