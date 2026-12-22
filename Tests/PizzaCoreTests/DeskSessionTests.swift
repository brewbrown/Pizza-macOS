// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class DeskSessionTests: XCTestCase {
    let start = Date(timeIntervalSince1970:1800000000)
    func sample(_ t:Double, _ level:Int = 80, ac:Bool = true, charging:Bool = false, connected:Bool? = true,
                ma:Int? = 0, full:Bool? = false, stamp:Double? = nil) -> Sample {
        Sample(date:start.addingTimeInterval(t),percent:level,onAC:ac,charging:charging,
               temperatureC:nil,cycles:nil,millivolts:nil,milliamps:ma,externalConnected:connected,
               rawCurrent:nil,rawMax:nil,registryUpdatedAt:start.addingTimeInterval(stamp ?? t),
               temperatureSource:nil,fullyCharged:full)
    }
    func testFullRequestIsNotProofOfCompletion() {
        var s = DeskSession()
        s.accept(sample(0),now:start,override:.requested)
        XCTAssertEqual(s.lastOverride,start)
        XCTAssertNil(s.lastFull)
        XCTAssertTrue(FullRequest(state:1).blocksNewLimit)
        XCTAssertFalse(FullRequest(state:0).blocksNewLimit)
        for invalid in [Int32(-1),2,Int32.max] {
            XCTAssertEqual(FullRequest(state:invalid),.unknown)
            XCTAssertNotNil(FullRequest(state:invalid).trialPause)
        }
        XCTAssertNil(FullRequest.notObserved.trialPause)
        XCTAssertNotNil(FullRequest.requested.trialPause)
    }
    func testACIdleAndCadence() {
        var s = DeskSession()
        for t in 0...120 {
            let row = sample(Double(t),stamp:Double(t/60*60))
            s.accept(row,now:row.date,override:.notObserved)
        }
        XCTAssertEqual(s.confirmedUpdates,3)
        XCTAssertEqual(s.flow,.idle)
        XCTAssertEqual(s.currentIdleSeconds,120)
        XCTAssertEqual(s.acSeconds,120)
        XCTAssertEqual(s.idlePercent,100)
        XCTAssertEqual(s.chargeSeconds,0)
        XCTAssertEqual(s.startCount,0)
    }
    func testChargingAndTransitionsAreDistinct() {
        var s = DeskSession()
        for row in [sample(0,60),sample(60,60),sample(120,61,charging:true,ma:1100),
                    sample(180,62,charging:true,ma:700),sample(240,63),sample(300,63)] {
            s.accept(row,now:row.date,override:.notObserved)
        }
        XCTAssertEqual(s.startCount,1)
        XCTAssertEqual(s.acSeconds,300)
        XCTAssertEqual(s.idleSeconds,120)
        XCTAssertEqual(s.chargeSeconds,60)
        XCTAssertEqual(s.unclassifiedSeconds,120)
        XCTAssertEqual(s.sixtiesSeconds,300)
        XCTAssertEqual(s.currentIdleSeconds,60)
        XCTAssertEqual(s.idlePercent,40)
    }
    func testUnknownCurrentIsNeverIdle() {
        var s = DeskSession()
        for row in [sample(0,ma:nil),sample(60,ma:nil),sample(120,ma:-30)] {
            s.accept(row,now:row.date,override:.unknown)
        }
        XCTAssertEqual(s.flow,.current)
        XCTAssertEqual(s.unclassifiedSeconds,120)
        XCTAssertEqual(s.idleSeconds,0)
        XCTAssertEqual(s.chargeSeconds,0)
    }
    func testSleepGapAndStaleDataAreExcluded() {
        var s = DeskSession()
        for t in [0.0,60,300,360] {
            let row = sample(t)
            s.accept(row,now:row.date,override:.unknown)
        }
        XCTAssertEqual(s.idleSeconds,120)
        s.interrupt()
        XCTAssertEqual(s.currentIdleSeconds,0)
        s.accept(sample(420),now:start.addingTimeInterval(420),override:.unknown)
        XCTAssertEqual(s.idleSeconds,120)
        s.accept(sample(480),now:start.addingTimeInterval(680),override:.unknown)
        XCTAssertEqual(s.flow,.missing)
        XCTAssertEqual(s.acSeconds,120)
    }
    func testDisconnectWithinOneRegistryUpdateBreaksTrend() {
        var s = DeskSession()
        for row in [sample(0),sample(10,ac:false,connected:false,stamp:0),sample(15,stamp:0),sample(60)] {
            s.accept(row,now:row.date,override:.unknown)
        }
        XCTAssertEqual(s.idleSeconds,0)
        XCTAssertNil(s.idlePercent)
        XCTAssertEqual(s.confirmedUpdates,2)
    }
    func testFullNeedsAllSignals() {
        for row in [sample(0,99,full:true),sample(0,100),sample(0,100,charging:true,ma:50,full:true),
                    sample(0,100,connected:nil,full:true),sample(0,100,ac:false,full:true)] {
            var s = DeskSession()
            s.accept(row,now:row.date,override:.notObserved)
            XCTAssertNil(s.lastFull)
        }
        var s = DeskSession()
        s.accept(sample(0,100,full:true),now:start,override:.notObserved)
        XCTAssertEqual(s.flow,.full)
        XCTAssertEqual(s.lastFull,start)
        XCTAssertNil(s.lastOverride)
    }
    func testConflictsCannotLookLikeACIdle() {
        var s = DeskSession()
        s.accept(sample(0),now:start,override:.unknown,conflict:true)
        XCTAssertEqual(s.flow,.conflict)
        XCTAssertEqual(DeskFlow.read(sample(0,connected:false),now:start,conflict:false),.conflict)
        XCTAssertEqual(DeskFlow.read(sample(0,ac:false),now:start,conflict:false),.attached)
        XCTAssertEqual(DeskFlow.read(sample(0,ac:false,connected:false),now:start,conflict:false),.battery)
        XCTAssertEqual(DeskFlow.read(nil,now:start,conflict:false),.missing)
    }
}
