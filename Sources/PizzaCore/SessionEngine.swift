// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One operating-system preference, one lowering attempt, one owner.
/// No wall-power control. The app never owns the privileged writer.
public protocol SessionPort: AnyObject {
    func read() -> SessionInput
    func load() -> JournalView
    func replace(_ expected: SessionReceipt?, with next: SessionReceipt?) throws
    func change(_ expected: Int, to next: Int) -> Int
    func remindRegistration(_ receipt: SessionReceipt)
}

public extension SessionPort {
    // Only the protected service has a notification transport.
    func remindRegistration(_ receipt: SessionReceipt) {}
}

public struct SessionInput: Sendable {
    public let time: Date
    public let uptime: Double
    public let sample: Sample?
    public let registration: PowerRegistration
    public let full: FullRequest
    public let normal: Bool
    public let available: Bool
    public let value: Int?

    public init(time: Date, uptime: Double, sample: Sample?, registration: PowerRegistration,
                full: FullRequest, normal: Bool, available: Bool, value: Int?) {
        self.time=time; self.uptime=uptime; self.sample=sample; self.registration=registration
        self.full=full; self.normal=normal; self.available=available; self.value=value
    }

    public var readyFor75: Bool {
        sample?.percent == 80 && sample?.milliamps == 0 && sample?.charging == false &&
        blocked(target:75,descent:true) == nil
    }

    public static var supported: Bool {
        #if arch(arm64)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion == 27 && ChargePlatform.compatible
        #else
        return false
        #endif
    }

    public func blocked(target: Int, descent: Bool, starting: Bool = true) -> String? {
        guard LimitCatalog.trialLevels.contains(target) else { return tr("허용 범위를 벗어난 목표") }
        guard available else { return tr("앱 연결 중단 또는 다른 제어 감지") }
        guard time.timeIntervalSinceReferenceDate.isFinite, uptime.isFinite, uptime >= 0 else { return tr("시계 오류") }
        guard full == .notObserved else { return tr("잔량 보정 신호 감지 또는 미확인") }
        guard normal else { return tr("시스템 열 상태 확인 필요") }
        if starting && (value != 80 || registration != .limit(80)) { return tr("기존 80% 설정과 등록 확인 필요") }
        guard let s=sample, s.registryIsFresh(at:s.date), s.registryIsFresh(at:time),
              (0...15).contains(time.timeIntervalSince(s.date)), (20...100).contains(s.percent),
              let current=s.milliamps, (-40000...40000).contains(current),
              s.charging ? current >= 0 : current <= 0 else { return tr("측정값 누락 또는 불일치") }
        guard s.externalConnected == true && s.onAC else { return tr("외부 전원 사용 확인 필요") }
        guard let t=s.temperatureC, t.isFinite, (0..<40).contains(t) else { return tr("온도 미확인 또는 실험 범위 이탈") }
        if starting {
            guard current >= 0, s.percent <= 80 else { return tr("방전 중이거나 80% 초과") }
            guard descent == (s.percent > target) else { return tr("잔량 또는 방전 동의 조건 변경") }
        }
        return nil
    }
}

public enum SessionResult: Equatable, Sendable {
    case denied, waiting, monitoring, restoring, restored, external, uncertain, observing
    public var running: Bool { self == .waiting || self == .monitoring || self == .restoring }
}

/// Driven synchronously by the foreground helper, never by slider changes.
/// All terminal outcomes are sticky. A new process can only restore an old receipt.
public final class SessionEngine {
    private let port: any SessionPort
    private var receipt: SessionReceipt?
    public private(set) var lastObservation: SessionInput?
    private func observe() -> SessionInput {
        let x = port.read()
        lastObservation = x
        return x
    }
    private var previous: SessionInput?
    private var startUptime = 0.0
    private var restoreBegan = 0.0
    private var reached: Double?
    private var waitingForGauge = false
    private var hasRegistration = false
    private var remindedRegistration = false
    private var attempted = false
    private var check75 = false
    private var longObservation = false
    private var unattended = false
    public private(set) var registration75: SessionInput?
    public private(set) var result: SessionResult = .denied
    public private(set) var reason = tr("시작 전")
    public private(set) var hold = HoldSession(target: 50)

    private let scope:RecoveryScope?
    public init(port: any SessionPort, scope:RecoveryScope? = nil) {
        self.port = port
        self.scope = scope
    }

    private func finish(_ state: SessionResult, _ message: String) -> SessionResult {
        reason = message; result = state; return state
    }
    private func persist(_ next: SessionReceipt?) -> Bool {
        do {
            try port.replace(receipt, with:next)
            receipt = next
            return port.load() == (next.map(JournalView.record) ?? .absent)
        } catch { return false }
    }
    private func external(_ message: String) -> SessionResult {
        if var r = receipt {
            r.phase = .external
            guard persist(r) else { return finish(.uncertain,tr("다른 변경 감지 · 기록 보존")) }
        }
        return finish(.external,message)
    }
    // Remember conflicting evidence even when it appears only on one channel.
    // A later match to our old number does not give us control back.
    private func foreignPolicy(_ x: SessionInput, _ target: Int) -> Bool {
        if let value = x.value, value != 80 && value != target { return true }
        switch x.registration {
        case .ambiguous: return true
        case .limit(let n): return n != 80 && n != target
        case .unknown, .none: return false
        }
    }

    private func gap(_ a: SessionInput, _ b: SessionInput) -> Bool {
        let delta = b.uptime - a.uptime, wall = b.time.timeIntervalSince(a.time)
        return !(0...45).contains(delta) || !(0...45).contains(wall) || abs(wall-delta) > 3
    }

    // Separate entry point. No slider, timer or late callback can turn a brief
    // registration check into a long hold or change the target.
    @discardableResult public func startRegistrationCheck75() -> SessionResult {
        guard !attempted else { return result }
        check75 = true
        return start(target:75, descent:true)
    }

    @discardableResult public func startLongObservation50(descending: Bool) -> SessionResult {
        guard !attempted else { return result }
        return startLongObservation(target:50, descending:descending)
    }

    @discardableResult public func startLongObservation(target:Int, descending:Bool) -> SessionResult {
        guard !attempted else { return result }
        guard LimitCatalog.trialLevels.contains(target) else { return .denied }
        longObservation = true
        return start(target:target, descent:descending)
    }

    // Consent is tied to one existing observation. Preserve its identity across reboots.
    @discardableResult public func resume50(authorizedID: UUID) -> SessionResult {
        resumeObservation(authorizedID:authorizedID, target:50)
    }

    @discardableResult public func resumeObservation(authorizedID: UUID, target:Int) -> SessionResult {
        guard !attempted, LimitCatalog.trialLevels.contains(target),
              case .record(let r) = port.load(), r.id == authorizedID,
              r.phase == .observing, r.target == target, r.protection == scope,
              scope == nil || scope?.sameBoot(ChargePlatform.boot) == true else { return .denied }
        longObservation = true
        return begin(target:target, descent:false, resuming:r)
    }

    @discardableResult public func start(target:Int, descent:Bool) -> SessionResult {
        begin(target:target, descent:descent, resuming:nil)
    }

    private func begin(target:Int, descent requested:Bool, resuming old:SessionReceipt?) -> SessionResult {
        guard !attempted else { return result }
        attempted = true
        guard port.load() == (old.map(JournalView.record) ?? .absent) else { return finish(.denied,tr("기존 실험 기록 확인 필요")) }
        let a = observe()
        let descent = old == nil ? requested : false
        if let old {
            guard MenuPolicy.canResume(a.sample?.percent ?? -1, target:target), a.time >= old.started, old.lastAutomaticAttempt.map({ a.time.timeIntervalSince($0) >= 3600 }) ?? true
            else { return finish(.denied,tr("자동 재적용 대기")) }
            receipt = old
        }
        if check75 && !a.readyFor75 { return finish(.denied,tr("75% 점검에는 잔량 80%와 배터리 전류 0 mA가 필요합니다.")) }
        if let block = a.blocked(target:target,descent:descent) { return finish(.denied,block) }
        var r = old ?? SessionReceipt(id:UUID(),target:target,started:a.time,phase:.pending)
        if old == nil { r.protection=scope }
        r.phase = .pending
        if old != nil { r.lastAutomaticAttempt = a.time }
        guard persist(r) else { return finish(.denied,tr("복구 기록 저장 실패 · 요청 안 함")) }
        let b = observe()
        if let block = b.blocked(target:target,descent:descent) {
            _ = persist(old)
            return finish(.denied,block)
        }
        guard !check75 || b.readyFor75, let first=a.sample, !gap(a,b), b.sample?.conflicts(with:first) == false, port.load() == .record(r) else {
            _ = persist(old)
            return finish(.denied,tr("최종 점검에서 조건 변경"))
        }
        previous=b; startUptime=b.uptime
        hold = HoldSession(target:target)
        let write = port.change(80,to:target)
        if write == 0 { var stopped = old; stopped?.lastAutomaticAttempt = a.time; _ = persist(stopped); return finish(.denied,tr("조건 변경으로 요청 취소")) }
        // Even an ambiguous API response can mean the value was written.
        // Never lower again. Only attempt a bounded rollback if still ours.
        if write != 1 {
            let observed = observe()
            if foreignPolicy(observed, target) { return external(tr("외부 변경 감지 · 복원 중단")) }
            guard observed.value == target else { return finish(.uncertain,tr("저장 결과 미확인 · 재시도 안 함")) }
            return restore(observed, cause:tr("통지 결과 미확인"))
        }
        r.phase = .active
        if !persist(r) {
            guard case .record(let saved) = port.load(), saved.id == r.id, saved.target == target,
                  saved.phase == .pending || saved.phase == .active else {
                return finish(.uncertain,tr("복구 기록 확인 필요"))
            }
            receipt = saved
            return restore(observe(),cause:tr("기록 갱신 실패"))
        }
        return finish(.waiting,tr("저장 확인 · 전원 서비스 등록 대기"))
    }

    @discardableResult public func tick(stop:Bool = false) -> SessionResult {
        guard result.running, let r=receipt else { return result }
        guard port.load() == .record(r) else { return finish(.uncertain,tr("복구 기록 변경")) }
        let x = observe()
        if result == .restoring { return checkRestore(x) }
        if foreignPolicy(x, r.target) { return external(tr("외부 변경 감지 · 설정 유지")) }
        if x.value == 80 { return baseline(x) }
        if x.value == nil { return restore(x, cause:tr("저장된 한도 조회 실패")) }
        if stop { return restore(x,cause:tr("중지 요청")) }
        if let old = previous, gap(old,x) { return restore(x,cause:tr("절전 또는 관측 공백")) }
        previous=x
        if let block=x.blocked(target:r.target,descent:false,starting:false) { return restore(x,cause:block) }
        let elapsed=x.uptime-startUptime
        if check75 {
            guard (0..<60).contains(elapsed), (0..<60).contains(x.time.timeIntervalSince(r.started)) else {
                return restore(x,cause:tr("75% 등록 확인 시간 만료"))
            }
            if x.value == 75 && x.registration == .limit(75) {
                registration75 = x
                return restore(x,cause:tr("75% 저장과 등록 확인"))
            }
            guard x.sample?.percent == 80, x.sample?.milliamps == 0, x.sample?.charging == false else {
                return restore(x,cause:tr("등록 전 전류 또는 잔량 변화"))
            }
            guard x.registration == .limit(80) || x.registration == .none else {
                return restore(x,cause:tr("등록 상태 미확인"))
            }
            return finish(.waiting,tr("75% 등록 확인 중 · 확인 즉시 80% 복원 시도"))
        }
        guard longObservation || elapsed < 14400 else { return restore(x,cause:tr("최대 4시간 경과")) }
        guard let s=x.sample else { return restore(x,cause:tr("배터리 정보 누락")) }
        if s.percent < r.target-2 && (s.milliamps ?? 0) < 0 {
            return restore(x,cause:tr("목표 아래에서 계속 방전"))
        }
        if s.percent > r.target+2 && s.charging && elapsed >= 180 {
            return restore(x,cause:tr("목표 위에서 충전 지속"))
        }
        if x.registration != .limit(r.target) {
            if !hasRegistration && elapsed < 300 && (x.registration == .limit(80) || x.registration == .none) {
                // The preference has already been saved. Never lower twice,
                // restart the deadline, or treat a notification as confirmation.
                if longObservation, scope != nil, r.phase == .active, r.lastAutomaticAttempt == nil,
                   !remindedRegistration, (8..<45).contains(elapsed),
                   x.value == r.target, x.registration == .limit(80) {
                    remindedRegistration = true
                    port.remindRegistration(r)
                }
                return finish(.waiting,tr("전원 서비스 등록 대기"))
            }
            return restore(x,cause:tr("한도 등록 지연 또는 변경"))
        }
        if longObservation {
            var observing = r
            observing.phase = .observing
            guard persist(observing) else {
                return finish(.uncertain, tr("장기 관측 기록을 확인하지 못했습니다. 80% 복원 필요"))
            }
            return finish(.observing, tr("\(r.target)% 등록 확인 · 상시 관리 시작"))
        }
        hasRegistration = true
        if reached == nil && abs(s.percent-r.target) <= 2 { reached = x.uptime }
        if let reached {
            hold.accept(s)
            if abs(s.percent-r.target) > 2 { return restore(x,cause:tr("유지 구간 이탈")) }
            if x.uptime-reached >= 4200 { return restore(x,cause:tr("70분 관측 종료")) }
        }
        return finish(.monitoring,reached == nil ? tr("등록 확인 · 목표 접근 중") : tr("등록 확인 · 전류 관측 중"))
    }

    @discardableResult public func recoverIfUnsafe(target:Int) -> SessionResult {
        guard !attempted, case .record(let record)=port.load(), record.target==target,
              record.phase == .observing else { return .denied }
        let initial=observe()
        guard initial.permitsSafetyRestore(target:target), port.load() == .record(record) else { return .denied }
        unattended=true
        return recover(firstReading:initial)
    }

    // Explicitly confirmed recovery never resumes an interrupted trial.
    @discardableResult public func recover(firstReading: SessionInput? = nil) -> SessionResult {
        guard !attempted else { return result }
        attempted = true
        guard case .record(let r)=port.load(), LimitCatalog.trialLevels.contains(r.target) else {
            return finish(.denied,tr("복원 대상 확인 불가"))
        }
        receipt=r
        let x=observe()
        if unattended && !x.permitsSafetyRestore(target:r.target) { return finish(.denied,tr("자동 복원 조건 변경")) }
        if x.value == 80 && x.registration == .limit(80) { return baseline(x) }
        guard r.phase != .external else { return finish(.external,tr("외부 설정 유지 · 현재 한도 확인 필요")) }
        if let firstReading, foreignPolicy(firstReading, r.target) {
            return external(tr("복구 확인 중 다른 한도 감지 · 설정 유지"))
        }
        return restore(x,cause:tr("이전 실행 복구"))
    }

    private func baseline(_ x:SessionInput) -> SessionResult {
        guard x.value == 80, x.registration == .limit(80), persist(nil) else {
            return finish(.uncertain,tr("80% 설정과 등록이 모두 확인될 때까지 기록 보존"))
        }
        return finish(.restored,tr("기존 80% 설정과 등록 확인"))
    }
    private func restore(_ x: SessionInput, cause: String) -> SessionResult {
        guard var r = receipt, port.load() == .record(r), r.phase != .external else {
            return finish(.uncertain, tr("복원 조건 확인 필요"))
        }
        if foreignPolicy(x, r.target) { return external(tr("다른 한도 또는 복수 정책 감지 · 설정 유지")) }
        if x.value == 80 { return baseline(x) }

        // Publish the halt before waiting. A missing reading may never resume
        // monitoring, and an unreadable channel never authorizes a write.
        if r.phase != .restoring {
            r.phase = .restoring
            guard persist(r) else { return finish(.uncertain, tr("복원 기록 확인 필요")) }
        }
        if !waitingForGauge { restoreBegan = x.uptime }
        waitingForGauge = true
        let wait = tr("저장값, 전원 등록 또는 완충 상태 확인 중 · 80% 복원 대기")
        guard x.value == r.target, x.registration != .unknown, x.full == .notObserved else {
            return finish(.restoring, wait)
        }

        // Saving the receipt can block. Sample both channels again immediately
        // before restoration. The native adapter also checks the expected value.
        let fresh = observe()
        if foreignPolicy(fresh, r.target) { return external(tr("복원 직전 다른 설정 감지 · 설정 유지")) }
        if fresh.value == 80 { return baseline(fresh) }
        guard fresh.value == r.target, fresh.registration != .unknown, fresh.full == .notObserved else {
            return finish(.restoring, wait)
        }
        guard (0..<300).contains(fresh.uptime - restoreBegan), !gap(x, fresh),
              port.load() == .record(r) else {
            return finish(.uncertain, tr("복원 직전 확인 실패 · 기록 보존"))
        }
        if unattended && !fresh.permitsSafetyRestore(target:r.target) {
            return finish(.uncertain,tr("자동 복원 조건 변경 · 수동 확인 필요"))
        }
        waitingForGauge = false
        restoreBegan = fresh.uptime
        if r.protection != nil {
            r.recoveryIssued=true
            guard persist(r) else { return finish(.uncertain,tr("복원 명령 기록 실패")) }
        }
        let wrote = port.change(r.target, to: 80)
        if wrote != 1 {
            let observed = observe()
            if foreignPolicy(observed, r.target) { return external(tr("다른 설정 감지 · 복원 중단")) }
            if observed.value == 80 && observed.registration == .limit(80) { return baseline(observed) }
            if wrote == 0 { return finish(.uncertain, tr("복원 전 조건 변경 · 기록 보존")) }
        }
        return finish(.restoring, cause + tr(" · 80% 복원 확인 중"))
    }

    private func checkRestore(_ x: SessionInput) -> SessionResult {
        guard let r = receipt else { return finish(.uncertain, tr("복구 기록 확인 필요")) }
        if foreignPolicy(x, r.target) { return external(tr("다른 설정 감지 · 복원 중단")) }
        guard (0..<300).contains(x.uptime - restoreBegan) else {
            return finish(.uncertain, tr("복원 확인 시간 초과 · 복구 기록 보존"))
        }
        if waitingForGauge { return restore(x, cause:tr("복원 조건 재확인")) }
        if x.value == 80 && x.registration == .limit(80) { return baseline(x) }
        return .restoring
    }
}

extension SessionInput {
    /// The app verifies persistence. Both processes verify ownership, fresh AC
    /// readings and normal temperature before permitting unattended recovery.
    public func permitsSafetyRestore(target:Int) -> Bool {
        guard blocked(target:target, descent:false, starting:false) == nil,
              value == target, registration == .limit(target), let sample else { return false }
        return (sample.percent <= target-10 && !sample.charging) ||
               (sample.percent > target+2 && sample.charging)
    }
}
