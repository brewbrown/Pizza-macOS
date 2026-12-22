// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore
final class PizzaControlTests:XCTestCase {
    func testSliderAndReconnect() {
        for p in 0...100 {
            for ac in [true,false] {
                for active in [true,false] {
                    for armed in [true,false] {
                        let actual=PizzaAction.decide(armed:armed,active:active,plugged:ac,percent:p,manual:80,registration:.limit(80),blocked:false)
                        let expected:PizzaAction? = !ac || p<20 ? nil : active ? (p<=50 ? .resume : nil) : (armed && p<=80 ? .apply : nil)
                        XCTAssertEqual(actual,expected)
                    }
                }
            }
        }
    }
    func testNoRedundantWritesOrOverridingOtherSettings() {
        for n in [50,55,75,80,100] {
            for reg in [PowerRegistration.none,.unknown,.limit(50),.limit(80)] {
                for blocked in [true,false] {
                    let actual=PizzaAction.decide(armed:true,active:false,plugged:true,percent:49,manual:n,registration:reg,blocked:blocked)
                    XCTAssertEqual(actual,n==80 && reg == .limit(80) && !blocked ? .apply : nil)
                }
            }
        }
    }
    func testPassiveAndActiveWarnings() {
        let now=Date(),id=UUID()
        let row=Sample(date:now,percent:39,onAC:true,charging:false,temperatureC:35,cycles:nil,millivolts:nil,milliamps:0,externalConnected:true,rawCurrent:nil,rawMax:nil,registryUpdatedAt:now,temperatureSource:nil)
        for managing in [true,false] {
            var watch=ObservationWatch()
            for t in stride(from:0.0,through:300,by:30) {
                let warnings=watch.evaluate(id:id,uptime:t,heat:.normal,row:row,manual:managing ? 50 : 80,registration:.limit(managing ? 50 : 80),override:.notObserved,managing50:managing)
                XCTAssertEqual(warnings,managing && t==300 ? [.undercharge] : [])
            }
        }
    }
}

extension PizzaControlTests {
    func testControlProtocolOnlyAllowsKnownTargetActionPairs() {
        var sent=Set<UInt8>([4])
        for action in [PizzaAction.apply,.resume,.restore,.safetyRestore] {
            for n in 0...100 {
                guard let byte=action.encode(target:n) else {
                    XCTAssertFalse(LimitCatalog.trialLevels.contains(n)); continue
                }
                XCTAssertTrue(LimitCatalog.trialLevels.contains(n))
                XCTAssertTrue(sent.insert(byte).inserted)
                XCTAssertEqual(PizzaAction.decode(byte)?.action,action)
                XCTAssertEqual(PizzaAction.decode(byte)?.target,n)
            }
        }
        XCTAssertEqual(sent.count,25)
        for b in UInt8.min...UInt8.max { XCTAssertEqual(PizzaAction.decode(b) != nil,sent.contains(b)) }
    }
    func testResumeWindowFollowsSelectedLimit() {
        for target in 45...80 {
            for p in 0...100 {
                let expected=LimitCatalog.trialLevels.contains(target) && p>=20 && p<=target
                XCTAssertEqual(PizzaAction.decide(armed:false,active:true,plugged:true,percent:p,
                    manual:80,registration:.limit(80),blocked:false,target:target),expected ? .resume : nil)
            }
        }
    }
}
