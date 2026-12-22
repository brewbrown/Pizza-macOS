// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

// The normal app never links this target. A proposed target is distinct
// from a saved target, a live registration and confirmed electrical behavior.
struct Desk60Plan {
    enum Approach { case waitForSixty, allowSingleDescent }
    enum Action: Equatable { case wait, request60, observe, finish, cancel, outsideChange }
    struct Input {
        var seconds: Double
        var setting: Int?
        var registration: PowerRegistration
        var percent: Int?
        var ready: Bool
        var temporaryFull: FullRequest
        var stopping = false
    }
    private(set) var issued = false
    private(set) var registered = false
    private(set) var reached: Double?
    private(set) var stopped = false
    let approach: Approach
    init(_ approach: Approach) { self.approach = approach }
    mutating func next(_ x: Input) -> Action {
        if stopped { return .wait }
        func end(_ action: Action) -> Action { stopped = true; return action }
        guard x.seconds.isFinite, x.seconds >= 0, x.seconds < 14400,
              !x.stopping, x.ready, x.temporaryFull == .notObserved,
              let n = x.percent, (55...80).contains(n) else { return end(.cancel) }
        if !issued {
            guard x.setting == 80, x.registration == .limit(80) else { return end(.cancel) }
            if n > 60 && approach == .waitForSixty { return .wait }
            issued = true
            return .request60
        }
        guard let value = x.setting else { return end(.cancel) }
        guard value == 60 else { return end(.outsideChange) }
        if x.registration == .limit(60) {
            registered = true
        } else {
            guard !registered, x.seconds < 300,
                  x.registration == .limit(80) || x.registration == .none else { return end(.cancel) }
            return .wait
        }
        if let reached {
            guard (58...62).contains(n) else { return end(.cancel) }
            if x.seconds - reached >= 4200 { return end(.finish) }
        } else if (58...62).contains(n) {
            reached = x.seconds
        } else if x.seconds >= 10200 {
            return end(.cancel)
        }
        return .observe
    }
    func mayRestore(setting: Int?) -> Bool { issued && setting == 60 }
}
