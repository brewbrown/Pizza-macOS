// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Dragging changes only this value. No setter, hardware handle or timer here.
public struct LimitPlan: Equatable, Sendable {
    public let upper: Int
    public let lower: Int
    public var experimental: Bool { upper < 80 }
    public static let choices = LimitCatalog.trialLevels + LimitCatalog.levels
    public static let recommended = LimitPlan(upper:55, lower:50)

    /// A saved range takes precedence over the older single-limit preference.
    /// Only migrate the former default on the first load of the new version.
    public static func initial(saved:[Int]?, preferred:Int?, migrated:Bool) -> LimitPlan {
        if let saved, saved.count == 2 {
            if !migrated && saved == [55,60] { return .recommended }
            let plan = LimitPlan(upper:saved[1], lower:saved[0])
            // A malformed pair must not silently turn into a different range.
            if saved == [plan.lower,plan.upper] { return plan }
        }
        if let preferred, LimitCatalog.levels.contains(preferred) {
            return LimitPlan(upper:preferred)
        }
        return .recommended
    }

    public init(upper:Int, lower:Int? = nil) {
        guard Self.choices.contains(upper) else { self = .recommended; return }
        let high = upper
        self.upper = high
        if high < 80, let low=lower, low >= 50, low < high, low % 5 == 0 {
            self.lower = low
        } else {
            self.lower = high >= 80 ? high : max(50,high-5)
        }
    }
    public init(slider: Double) {
        let clamped = slider.isFinite ? min(100,max(50,slider)) : Double(Self.recommended.upper)
        self.init(upper:Int((clamped/5).rounded())*5)
    }
    public var label:String { lower == upper ? "\(upper)%" : "\(lower)–\(upper)%" }
}

/// A readback and a power-service registration are independent observations.
/// Matching observations are not proof the battery is physically held.
public enum LimitAgreement: Equatable, Sendable {
    case unavailable, unregistered, inconsistent, multiple, matching, unrestricted, gauging
    public init(manual:Int?, registration:PowerRegistration, request:FullRequest) {
        if request == .requested { self = .gauging; return }
        guard let manual else { self = .unavailable; return }
        switch registration {
        case .unknown: self = .unavailable
        case .ambiguous: self = .multiple
        case .none: self = manual == 100 ? .unrestricted : .unregistered
        case .limit(let n): self = n == manual ? .matching : .inconsistent
        }
    }
    public var conflict:Bool { self == .inconsistent || self == .multiple }
    public var label:String {
        switch self {
        case .matching: tr("두 값 일치")
        case .gauging: tr("일시 완충 우선")
        case .multiple: tr("복수 정책 감지")
        case .inconsistent: tr("한도 불일치")
        case .unavailable: tr("재확인 필요")
        case .unregistered: tr("등록 없음")
        case .unrestricted: tr("제한 없음")
        }
    }
    public static func trialAllowed(manual:Int?, registration:PowerRegistration, request:FullRequest,
                                    heat:HeatGuard.State, temperature:Double?) -> Bool {
        manual == 80 && registration == .limit(80) && request == .notObserved && heat == .normal &&
            temperature.map { $0.isFinite && (0..<40).contains($0) } == true
    }
}

/// A saved choice is provisional until the first verified system reading.
/// A new user draft survives repeated readings of the same limit.
public struct LimitSelectionSync {
    private var last:Int?
    private var drafting=false
    public init() {}
    public mutating func edited(){ drafting=true }
    public mutating func discard(){ drafting=false }
    public mutating func resolve(confirmed:Int?, selected:Int, paused:Bool) -> Int? {
        guard !paused, let n=confirmed, LimitPlan.choices.contains(n) else { return nil }
        let changed=last != nil && last != n
        last=n
        if n==selected { drafting=false; return nil }
        guard !drafting || changed else { return nil }
        drafting=false
        return n
    }
}
