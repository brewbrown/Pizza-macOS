// SPDX-License-Identifier: MPL-2.0
import XCTest
import SwiftUI
@testable import PizzaCore
@testable import PizzaMenu

final class MenuMonitorTests: XCTestCase {
    let end = Date(timeIntervalSince1970: 1_735_689_600)
    let size = CGSize(width:306, height:106)
    func sample(_ offset: Int, input:Double? = 15, load:Double = 15, lag:Int = 0, percent:Int = 50, current:Int = 0, temperature:Double? = 31.2) -> Sample {
        let date = end.addingTimeInterval(Double(offset))
        return Sample(date:date,percent:percent,onAC:true,charging:current>0,temperatureC:temperature,cycles:128,
            millivolts:nil,milliamps:current,externalConnected:true,rawCurrent:nil,rawMax:nil,
            registryUpdatedAt:date.addingTimeInterval(-Double(lag)),temperatureSource:nil,
            systemLoadWatts:load,inputWatts:input,batteryWatts:0)
    }

    func snapshot(_ samples:[Sample], duration:Int = 900) -> MenuSnapshot {
        var timeline = PowerTimeline()
        for row in samples { timeline.append(row, now:row.date) }
        return MenuSnapshot(timeline:timeline,history:[],end:end,duration:duration)
    }

    func testNoOffsetForEqualWattagesAndIndependentLevelScale() {
        let plot = snapshot([sample(-60),sample(0)])
        XCTAssertEqual(plot.watts,20)
        let input = plot.trace(.input,size:size).line.boundingRect
        XCTAssertEqual(input,plot.trace(.load,size:size).line.boundingRect)
        XCTAssertEqual(input.minY,28,accuracy:0.01)
        XCTAssertEqual(plot.trace(.level,size:size).line.boundingRect.minY,53,accuracy:0.01)
        XCTAssertEqual(plot.trace(.level,size:size).area.boundingRect.maxY,103,accuracy:0.01)
    }

    func testMissingAndZero() {
        let plot = snapshot([sample(-5,input:nil),sample(0,input:nil)])
        XCTAssertTrue(plot.trace(.input,size:size).dots.isEmpty)
        XCTAssertTrue(plot.trace(.load,size:size).dots.isEmpty)
        XCTAssertFalse(plot.trace(.load,size:size).line.isEmpty)
        XCTAssertFalse(snapshot([sample(0)]).trace(.load,size:size).dots.isEmpty)
        let zero = snapshot([sample(-5,input:0),sample(0,input:0)])
        XCTAssertEqual(zero.trace(.input,size:size).line.boundingRect.minY,103,accuracy:0.01)
        let empty = snapshot([])
        XCTAssertTrue(empty.trace(.level,size:size).dots.isEmpty)
        XCTAssertGreaterThan(empty.watts,0)
    }

    func testChargingToDischargeToHoldIsOneLine() {
        var a=sample(-81,percent:51,current:2300)
        var b=sample(-60,current:-3700,temperature:nil)
        a.batteryWatts=28.76
        b.batteryWatts = -46.09
        let plot=snapshot([a,b,sample(0)])
        for signal in [MenuSnapshot.Signal.input,.load,.battery,.level] {
            let trace=plot.trace(signal,size:size)
            XCTAssertTrue(trace.dots.isEmpty)
            var lines=0
            trace.line.forEach { if case .line = $0 { lines+=1 } }
            XCTAssertEqual(lines,2)
        }
        XCTAssertFalse(plot.trace(.temperature,size:size).dots.isEmpty)
    }

    func testNoBridgeAcrossSleep() {
        let plot = snapshot([sample(-600),sample(-590),sample(-10),sample(0)])
        for signal in [MenuSnapshot.Signal.input,.load,.level] {
            var moves = 0
            plot.trace(signal,size:size).line.forEach { if case .move = $0 { moves += 1 } }
            XCTAssertEqual(moves,2)
        }
        XCTAssertFalse(plot.trace(.level,size:size).area.contains(CGPoint(x:200,y:80)))
    }

    func testAllPeriodsAndPeaks() {
        for interval in PlotWindow.allCases {
            let seconds = interval.rawValue
            let plot = snapshot([sample(-seconds-1),sample(-seconds),sample(0,input:102)], duration:seconds)
            XCTAssertEqual(plot.rows.count,2)
            XCTAssertEqual(plot.labels.count,seconds == 86400 ? 5 : 4)
            XCTAssertEqual(plot.watts,110)
        }
    }

    func testFullDayCost() {
        var timeline = PowerTimeline()
        for i in stride(from:-86400,through:0,by:5) {
            let row = sample(i,input:Double(15 + (i % 7)))
            timeline.append(row,now:row.date)
        }
        for seconds in [900,86400] {
            let start = Date()
            let plot = MenuSnapshot(timeline:timeline,history:[],end:end,duration:seconds)
            let merged = Date()
            for signal in [MenuSnapshot.Signal.input,.load,.level] {
                XCTAssertFalse(plot.trace(signal,size:size).line.isEmpty)
            }
            print("MenuMonitor \(plot.rows.count) points, merge \(merged.timeIntervalSince(start)*1000) ms, paths \(Date().timeIntervalSince(merged)*1000) ms")
            XCTAssertEqual(plot.rows.count,seconds/5+1)
        }
    }
}

extension MenuMonitorTests {
    func testLiveLimitAndPendingLabel() {
        for n in stride(from:50,through:100,by:5) {
            for pending in [false,true] {
                XCTAssertEqual(LimitScale.label(selected:80,draft:n,confirmed:80,pending:pending,topUp:false),"\(n)%")
            }
            XCTAssertEqual(LimitScale.label(selected:n,draft:nil,confirmed:80,pending:true,topUp:false),PizzaLanguage.current == .korean ? "목표 \(n)% · 확인 중" : "Target \(n)% · Checking")
            for width:CGFloat in [240,290,320] {
                let x=LimitScale.thumbOrigin(n,width:width,thumb:48)
                XCTAssertGreaterThanOrEqual(x,2.5)
                XCTAssertLessThanOrEqual(x+48,width-2.5)
                XCTAssertEqual(LimitScale.thumbOrigin(n,width:width,thumb:23),LimitScale.center(n,width:width)-11.5)
            }
        }
        XCTAssertEqual(LimitScale.label(selected:50,draft:nil,confirmed:50,pending:false,topUp:false),"50%")
        XCTAssertEqual(LimitScale.label(selected:80,draft:nil,confirmed:80,pending:false,topUp:true),PizzaLanguage.current == .korean ? "1회 완충  100%" : "Top-up  100%")
    }

    func testLimitScaleMatchesAllElevenStops() {
        for width:CGFloat in [290,292,370] {
            for n in LimitPlan.choices {
                let x=LimitScale.center(n,width:width)
                XCTAssertEqual(LimitScale.selection(at:x,width:width,managed:false),n)
                XCTAssertEqual(LimitScale.selection(at:x,width:width,managed:true),min(n,80))
            }
            XCTAssertEqual(LimitScale.selection(at:-5,width:width,managed:false),50)
            XCTAssertEqual(LimitScale.selection(at:width+5,width:width,managed:false),100)
            XCTAssertEqual(LimitScale.selection(at:width/2,width:width,managed:false),75)
        }
    }
    func testMonitoringHasSeparateAxesAndDoesNotSnapAcrossGaps() {
        let plot=snapshot([sample(-600),sample(-590),sample(-5),sample(0)])
        XCTAssertEqual(plot.range(.level),0...100)
        XCTAssertEqual(plot.range(.battery),(-10)...10)
        XCTAssertEqual(plot.range(.temperature),25...45)
        XCTAssertEqual(plot.trace(.battery,size:size).line.boundingRect.minY,53,accuracy:0.01)
        XCTAssertEqual(plot.trace(.temperature,size:size).line.boundingRect.minY,72,accuracy:0.01)
        XCTAssertNil(plot.nearest(to:end.addingTimeInterval(-300)))
        XCTAssertEqual(plot.nearest(to:end.addingTimeInterval(-1))?.date,end)
        XCTAssertEqual(PlotMode.power.signals,[.input,.load])
    }
    func testNewMonitorChannelsKeepBreaks() {
        let plot=snapshot([sample(-600),sample(-590),sample(-5),sample(0)])
        for signal:MenuSnapshot.Signal in [.battery,.temperature] {
            var starts=0
            plot.trace(signal,size:size).line.forEach{if case .move=$0 {starts+=1}}
            XCTAssertEqual(starts,2)
        }
    }
}

extension MenuMonitorTests {
    func testFiveMinuteIdleReadingsDrawOnePathForEverySignal() {
        // Simulate five-minute registry updates with varying observation delays.
        let samples = [(-660,40,2.5),(-360,45,10.0),(-60,15,30.0),(0,0,40.0)].map {
            (offset, lag, input) -> Sample in
            sample(offset + lag, input:input, load:input, lag:lag)
        }
        for period in PlotWindow.allCases {
            let plot = snapshot(samples,duration:period.rawValue)
            XCTAssertEqual(plot.rows.map(\.segment), [0,0,0,0])
            for signal: MenuSnapshot.Signal in [.input,.load,.level,.battery,.temperature] {
                var starts = 0, lines = 0
                plot.trace(signal,size:size).line.forEach {
                    if case .move = $0 { starts += 1 }
                    if case .line = $0 { lines += 1 }
                }
                XCTAssertEqual(starts, 1)
                XCTAssertGreaterThanOrEqual(lines, 3)
            }
            XCTAssertNotNil(plot.nearest(to:end.addingTimeInterval(-510)))
        }
    }
}
