// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaSignals

public enum SessionCommand: Equatable, Sendable {
    case check, recover, verify75, observe50, trial(Int, descent: Bool)
    public init?(_ args:[String]) {
        if args == ["--observe-50"] { self = .observe50; return }
        if args == ["--verify-75"] { self = .verify75; return }
        if args == ["--check"] { self = .check; return }
        if args == ["--recover"] { self = .recover; return }
        guard args.count == 2, ["--trial","--lower"].contains(args[0]),
              let t = Int(args[1]), String(t) == args[1], LimitCatalog.trialLevels.contains(t) else { return nil }
        self = .trial(t,descent:args[0] == "--lower")
    }
    public var resource: String {
        switch self {
        case .observe50: return "observe-50"
        case .verify75: return "verify-75"
        case .check: return "check"
        case .recover: return "recover"
        case let .trial(n,d): return (d ? "lower-" : "trial-") + String(n)
        }
    }
    public var target:Int? { if self == .observe50 { return 50 }; if self == .verify75 { return 75 }; if case .trial(let n,_) = self { return n }; return nil }
    public var confirmation: String {
        switch self {
        case .observe50: return "50-LOG"
        case .verify75: return "75-80"
        case .check: return ""
        case .recover: return "80"
        case let .trial(n,down): return down ? "\(n)-DOWN" : "\(n)"
        }
    }
    var pulseMode: Int32? {
        if self == .observe50 { return 3 }
        if self == .verify75 { return 2 }
        if case let .trial(n,down) = self, LimitCatalog.trialLevels.contains(n) { return down ? 1 : 0 }
        return nil
    }
    public func pulse() -> Bool {
        guard let n=target, let mode=pulseMode else { return false }
        return PizzaSessionPost(Int32(n),mode) == 1
    }
    public static func cancel() { _ = PizzaSessionPost(0,0) }
}

/// The long observation helper exits after publishing its receipt. A stop
/// broadcast is only useful for an unfinished command or a live short trial.
public enum SessionInterruption: Equatable, Sendable {
    case observe, interrupt, idle

    public static func decide(command: SessionCommand?, journal: JournalView) -> Self {
        if case let .record(r) = journal {
            if r.phase == .observing && LimitCatalog.trialLevels.contains(r.target) &&
                (command == nil || (command == .observe50 && r.target == 50)) {
                return .observe
            }
            if r.phase == .pending || r.phase == .active { return .interrupt }
        }
        return command == nil ? .idle : .interrupt
    }
}

/// Do not treat a cached battery reading returned at wake as a new sample.
public struct WakeSampleGate: Sendable {
    private var since: Date?
    public init() {}
    public mutating func begin(at time: Date) { since = time }
    public mutating func reset() { since = nil }
    public var waiting: Bool { since != nil }
    public func accepts(_ row: Sample?) -> Bool {
        guard let since, let row, let updated = row.registryUpdatedAt else { return false }
        return row.date >= since && updated >= since && row.registryIsFresh(at:row.date)
    }
}

// Display only. The helper independently repeats every check after approval.
public struct SessionPreview: Equatable, Sendable {
    public let target:Int
    public let descent:Bool
    public let created:Date
    public let issue:String?
    public var note:String {
        if let issue { return issue }
        return tr("읽기 점검 통과 · 관리자 설정과 실제 유지 여부는 미확인")
    }
    public init(target:Int,descent:Bool,input:SessionInput) {
        self.target=target; self.descent=descent; self.created=input.time
        self.issue=input.blocked(target:target,descent:descent)
    }
    public func valid(for command:SessionCommand,now:Date) -> Bool {
        issue == nil && command == .trial(target,descent:descent) && (0...120).contains(now.timeIntervalSince(created))
    }
}

public final class SessionPulse {
    private let stop:Int32, pulse:Int32
    private var last:TimeInterval?
    private var cancelled=false
    public convenience init?(command:SessionCommand) {
        guard let n=command.target, let mode=command.pulseMode else { return nil }
        self.init(n,mode)
    }
    public static func automatic() -> SessionPulse? { SessionPulse(50,4) }
    public static func requestCheck() -> Bool { PizzaRequestCheck() == 1 }
    public static func signalAutomatic() { _ = PizzaSessionPost(50,4) }
    private init?(_ n:Int,_ mode:Int32) {
        stop=PizzaSessionListen(0,0)
        pulse=PizzaSessionListen(Int32(n),mode)
        guard stop >= 0, pulse >= 0 else { return nil }
    }
    public var alive:Bool {
        let now=ProcessInfo.processInfo.systemUptime
        let event=PizzaSessionPulse(pulse)
        if event < 0 || PizzaSessionPulse(stop) != 0 { cancelled=true }
        guard !cancelled else { return false }
        if event == 1 { last=now }
        guard let last else { return false }
        return (0...20).contains(now-last)
    }
    deinit { PizzaSessionForget(stop); PizzaSessionForget(pulse) }
}
