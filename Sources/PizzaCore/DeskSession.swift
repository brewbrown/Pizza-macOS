// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaSignals

/// macOS may suspend its normal limit while requesting a full charge.
/// No observed request is weaker evidence than a published negative.
public enum FullRequest: Int32, Sendable {
    case unknown = -1, notObserved = 0, requested = 1
    public init(state: Int32) { self = FullRequest(rawValue:state) ?? .unknown }
    public static func read() -> Self {
        guard #available(macOS 27.0, *) else { return .unknown }
        return Self(state:PizzaReadFullRequest())
    }
    public var label: String {
        switch self {
        case .unknown: tr("확인 불가")
        case .notObserved: tr("감지 안 됨")
        case .requested: tr("요청 감지")
        }
    }
    public var blocksNewLimit: Bool { self == .requested }
    public var trialPause: String? {
        switch self {
        case .requested: tr("macOS가 일시 완충을 요청했습니다. 해제될 때까지 실험을 보류합니다.")
        case .unknown: tr("macOS의 일시 완충 신호를 읽지 못해 실험을 보류합니다.")
        case .notObserved: nil
        }
    }
}

public enum DeskFlow: String, Sendable {
    case idle = "외부 전원 · 배터리 0mA"
    case charging = "외부 전원 · 충전 중"
    case full = "완충 관측 · 외부 전원"
    case battery = "배터리 사용 중"
    case attached = "연결 중 · 배터리 사용"
    case current = "외부 전원 · 전류 감지"
    case noCurrentInfo = "외부 전원 · 전류 미확인"
    case missing = "측정 대기"
    case conflict = "신호 불일치"

    public static func read(_ row: Sample?, now: Date, conflict: Bool) -> Self {
        guard let row, (0...100).contains(row.percent), (0...180).contains(now.timeIntervalSince(row.date)),
              row.registryIsFresh(at:row.date), row.registryIsFresh(at:now) else { return .missing }
        if conflict || (!row.onAC && row.charging) || (row.onAC && row.externalConnected == false) {
            return .conflict
        }
        guard row.onAC else { return row.externalConnected == true ? .attached : .battery }
        guard row.externalConnected == true else { return .missing }
        if row.charging { return row.milliamps.map { $0 < 0 } == true ? .conflict : .charging }
        guard let current = row.milliamps else { return .noCurrentInfo }
        if current != 0 { return .current }
        if row.percent == 100 && row.fullyCharged == true { return .full }
        return .idle
    }
    var idle: Bool { self == .idle || self == .full }
    var ac: Bool { idle || self == .charging || self == .current || self == .noCurrentInfo }
}

/// Aggregate for this execution only. Each new interval needs independent fresh
/// end points. No history file, extrapolation across sleep, or timer-based credit.
public struct DeskSession: Sendable {
    public init() {}
    public private(set) var flow: DeskFlow = .missing
    public private(set) var acSeconds = 0.0
    public private(set) var idleSeconds = 0.0
    public private(set) var chargeSeconds = 0.0
    public private(set) var sixtiesSeconds = 0.0
    public private(set) var highSeconds = 0.0
    public private(set) var startCount = 0
    public private(set) var lastFull: Date?
    public private(set) var lastOverride: Date?
    public private(set) var currentIdleSeconds = 0.0
    public private(set) var confirmedUpdates = 0
    public var unclassifiedSeconds: Double { max(0, acSeconds - idleSeconds - chargeSeconds) }
    private var anchor: Sample?
    private var latestStamp: Date?
    private var latestWall: Date?

    public mutating func interrupt() {
        anchor = nil
        currentIdleSeconds = 0
        flow = .missing
    }

    public mutating func accept(_ sample: Sample?, now: Date, override: FullRequest, conflict: Bool = false) {
        if override == .requested { lastOverride = now }
        let newFlow = DeskFlow.read(sample, now:now, conflict:conflict)
        let oldFlow = flow
        flow = newFlow
        guard let row = sample, newFlow.ac, let stamp = row.registryUpdatedAt else {
            anchor = nil
            currentIdleSeconds = 0
            return
        }
        if let latestStamp, stamp <= latestStamp {
            if stamp < latestStamp || oldFlow != newFlow || anchor?.percent != row.percent ||
               anchor?.milliamps != row.milliamps || anchor?.rawCurrent != row.rawCurrent {
                anchor = nil
                currentIdleSeconds = 0
            }
            return
        }
        if let latestWall, row.date <= latestWall { interrupt(); return }
        latestStamp = stamp
        latestWall = row.date
        confirmedUpdates += 1
        if row.percent == 100 && row.fullyCharged == true && !row.charging { lastFull = row.date }
        defer { anchor = row }
        guard let old = anchor, let previousStamp = old.registryUpdatedAt,
              !row.conflicts(with:old) else { currentIdleSeconds = 0; return }
        let span = row.date.timeIntervalSince(old.date)
        let gap = stamp.timeIntervalSince(previousStamp)
        guard span > 0 && span <= 180 && gap > 0 && gap <= 180 else {
            currentIdleSeconds = 0
            return
        }
        acSeconds += span
        if oldFlow.idle && newFlow.idle {
            idleSeconds += span
            currentIdleSeconds += span
        } else { currentIdleSeconds = 0 }
        if oldFlow == .charging && newFlow == .charging { chargeSeconds += span }
        if oldFlow.idle && newFlow == .charging { startCount += 1 }
        if (60...69).contains(old.percent) && (60...69).contains(row.percent) { sixtiesSeconds += span }
        if old.percent > 80 && row.percent > 80 { highSeconds += span }
    }
    public var idlePercent: Int? {
        guard acSeconds >= 60 else { return nil }
        return Int((100 * idleSeconds / acSeconds).rounded())
    }
    public var explanation: String {
        switch flow {
        case .idle: tr("어댑터가 연결돼 있고 배터리 전류는 0 mA입니다. 현재 충전은 멈춰 있습니다.")
        case .charging: tr("배터리를 충전 중입니다. 시스템 한도에 도달한 뒤 전류가 멈추는지 확인합니다.")
        case .full: tr("100%에서 충전 완료 신호를 확인했습니다. 잔량계 보정 완료 여부는 알 수 없습니다.")
        case .current: tr("외부 전원을 쓰고 있지만 배터리 전류가 측정됩니다. 부하와 다음 측정값을 함께 확인하세요.")
        case .noCurrentInfo: tr("배터리 전류를 읽을 수 없어 0 mA 시간에는 포함하지 않습니다.")
        case .battery: tr("지금은 배터리로 동작합니다. 어댑터 연결 시간 집계를 잠시 멈춥니다.")
        case .attached: tr("전원이 연결돼 있지만 Mac은 배터리를 사용 중입니다. 연결 상태와 어댑터 용량을 확인하세요.")
        case .missing: tr("배터리 정보가 갱신되면 측정을 재개합니다.")
        case .conflict: tr("전원 신호가 일치하지 않습니다. 이 구간은 집계에서 제외합니다.")
        }
    }
}
