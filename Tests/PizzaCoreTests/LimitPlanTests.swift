// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class LimitPlanTests: XCTestCase {
    func testSliderStopsAndMinimum() {
        XCTAssertEqual(LimitPlan.choices,Array(stride(from:50,through:100,by:5)))
        for n in 0...1100 {
            let p=LimitPlan(slider:Double(n)/10)
            XCTAssertTrue(LimitPlan.choices.contains(p.upper))
            XCTAssertEqual(p.experimental, p.upper < 80)
            XCTAssertTrue(p.lower >= 50 && p.lower <= p.upper)
        }
        XCTAssertEqual(LimitPlan(slider:52.5).upper,55)
        XCTAssertEqual(LimitPlan(slider:97.5).upper,100)
        for n:Double in [.nan,.infinity,-.infinity] {
            XCTAssertEqual(LimitPlan(slider:n),.recommended)
        }
        XCTAssertEqual(LimitPlan(slider:-Double.greatestFiniteMagnitude).upper,50)
        XCTAssertEqual(LimitPlan(slider:Double.greatestFiniteMagnitude).upper,100)
    }
    func testMigrationAndObservationRanges() {
        XCTAssertEqual(LimitPlan.recommended.upper,55)
        XCTAssertEqual(LimitPlan.recommended.lower,50)
        for n in [Int.min,40,45,49,51,76,101,Int.max] {
            XCTAssertEqual(LimitPlan(upper:n,lower:35),.recommended)
        }
        XCTAssertEqual(LimitPlan(upper:55,lower:40).label,"50–55%")
        XCTAssertEqual(LimitPlan(upper:60,lower:50).label,"50–60%")
        XCTAssertEqual(LimitPlan(upper:50).label,"50%")
        XCTAssertEqual(LimitPlan(upper:80,lower:60).label,"80%")
    }
    func testFormerDefaultMigratesOnlyOnce() {
        XCTAssertEqual(LimitPlan.initial(saved:[55,60],preferred:80,migrated:false),.recommended)
        let reselected = LimitPlan.initial(saved:[55,60],preferred:80,migrated:true)
        XCTAssertEqual(reselected.lower,55)
        XCTAssertEqual(reselected.upper,60)
        XCTAssertEqual(LimitPlan.initial(saved:[50,55],preferred:100,migrated:true),.recommended)
    }
    func testInitialPlanPreservesAllOtherValidSelections() {
        for migrated in [false,true] {
            for upper in LimitPlan.choices {
                for lower in LimitPlan.choices {
                    let plan = LimitPlan(upper:upper,lower:lower)
                    guard plan.lower == lower, [lower,upper] != [55,60] else { continue }
                    XCTAssertEqual(LimitPlan.initial(saved:[lower,upper],preferred:95,migrated:migrated),plan)
                }
            }
            for n in [80,85,90,95,100] {
                XCTAssertEqual(LimitPlan.initial(saved:nil,preferred:n,migrated:migrated),LimitPlan(upper:n))
                XCTAssertEqual(LimitPlan.initial(saved:[40,45],preferred:n,migrated:migrated),LimitPlan(upper:n))
            }
        }
    }
    func testNewAndMalformedSettingsUseRecommendation() {
        let invalid:[[Int]?] = [nil,[],[55],[50,55,60],[35,40],[40,45],[45,60],
                                [51,65],[55,61],[65,60],[60,60],[75,80],[Int.min,Int.max]]
        for migrated in [false,true] {
            for saved in invalid {
                for preferred:Int? in [nil,Int.min,40,45,60,75,81,101,Int.max] {
                    XCTAssertEqual(LimitPlan.initial(saved:saved,preferred:preferred,migrated:migrated),.recommended)
                }
            }
        }
    }
    func testGaugingAndDisagreementTakePriority() {
        XCTAssertEqual(LimitAgreement(manual:60,registration:.limit(80),request:.notObserved),.inconsistent)
        XCTAssertEqual(LimitAgreement(manual:60,registration:.limit(80),request:.requested),.gauging)
        XCTAssertEqual(LimitAgreement(manual:100,registration:.none,request:.notObserved),.unrestricted)
        XCTAssertEqual(LimitAgreement(manual:80,registration:.ambiguous,request:.notObserved),.multiple)
        XCTAssertEqual(LimitAgreement(manual:80,registration:.limit(80),request:.notObserved),.matching)
        XCTAssertEqual(LimitAgreement(manual:60,registration:.none,request:.notObserved),.unregistered)
        XCTAssertEqual(LimitAgreement(manual:nil,registration:.limit(80),request:.notObserved),.unavailable)
    }
    func testExperimentalGateFailsClosed() {
        for n:Int? in [nil,60,80,100] {
            for reg:PowerRegistration in [.unknown,.none,.ambiguous,.limit(60),.limit(80)] {
                for full:FullRequest in [.unknown,.requested,.notObserved] {
                    for warm: HeatGuard.State in [.unknown,.cooling,.warm,.serious,.normal,.critical] {
                        let b=LimitAgreement.trialAllowed(manual:n,registration:reg,request:full,heat:warm,temperature:31)
                        XCTAssertEqual(b,n==80 && reg == .limit(80) && full == .notObserved && warm == .normal)
                    }
                }
            }
        }
        for t:Double? in [nil, .nan, .infinity, -1, 40, 41] {
            XCTAssertFalse(LimitAgreement.trialAllowed(manual:80,registration:.limit(80),request:.notObserved,heat:.normal,temperature:t))
        }
    }
}
