// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

// No hardware, preferences, subprocesses or authorization during this test.
func verifyLab() {
    typealias Input = Desk60Plan.Input
    func input(_ time:Double = 0,_ percent:Int = 80,_ saved:Int? = 80,_ registration:PowerRegistration = .limit(80),
               ready:Bool = true,full:FullRequest = .notObserved,stop:Bool = false) -> Input {
        .init(seconds:time,setting:saved,registration:registration,percent:percent,ready:ready,temporaryFull:full,stopping:stop)
    }
    var checks = 0
    func check(_ ok:Bool) {
        guard ok else { fatalError("Desk60 simulation failed at check \(checks+1)") }
        checks += 1
    }
    var quiet = Desk60Plan(.waitForSixty)
    check(quiet.next(input()) == .wait)
    check(!quiet.issued)
    check(!quiet.mayRestore(setting:60))
    check(quiet.next(input(0,59)) == .request60)
    check(quiet.next(input(30,59,60)) == .wait)
    check(quiet.next(input(300,59,60)) == .cancel)
    check(quiet.mayRestore(setting:60))
    check(!quiet.mayRestore(setting:85))
    check(!quiet.mayRestore(setting:nil))
    for row in [input(0,81), input(0,54), input(0,60,nil),input(0,60,85),
                input(0,60,80,.limit(60)),input(0,60,80,.unknown),
                input(0,60,80,.none),input(0,60,80,.ambiguous),input(ready:false),
                input(full:.unknown),input(full:.requested),input(stop:true),input(.nan)] {
        var p = Desk60Plan(.allowSingleDescent)
        check(p.next(row) == .cancel && !p.issued)
        check(p.next(input()) == .wait && !p.issued)
    }
    var p = Desk60Plan(.allowSingleDescent)
    check(p.next(input()) == .request60)
    check(p.next(input(30,79,60,.none)) == .wait)
    check(p.next(input(60,78,60,.limit(60))) == .observe)
    check(p.registered && p.reached == nil)
    check(p.next(input(1800,62,60,.limit(60))) == .observe)
    check(p.next(input(5999,60,60,.limit(60))) == .observe)
    check(p.next(input(6000,60,60,.limit(60))) == .finish)
    check(p.next(input()) == .wait)
    for row in [input(90,60,60,.limit(60),full:.requested),input(90,60,60,.limit(60),ready:false),
                input(90,60,60,.limit(60),stop:true),input(90,60,60,.limit(80)),
                input(90,60,60,.none),input(90,60,60,.ambiguous),input(90,63,60,.limit(60)),
                input(90,57,60,.limit(60)),input(14400,60,60,.limit(60))] {
        var trial = Desk60Plan(.allowSingleDescent)
        check(trial.next(input()) == .request60)
        check(trial.next(input(60,60,60,.limit(60))) == .observe)
        check(trial.next(row) == .cancel && trial.mayRestore(setting:row.setting))
    }
    var other = Desk60Plan(.allowSingleDescent)
    check(other.next(input()) == .request60)
    check(other.next(input(60,60,85,.limit(85))) == .outsideChange)
    check(!other.mayRestore(setting:85))
    print("Desk60 simulated checks passed: \(checks)")
}
