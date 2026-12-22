// SPDX-License-Identifier: MPL-2.0
import XCTest
import SwiftUI
@testable import PizzaCore
@testable import PizzaMenu

final class ChartSizingTests: XCTestCase {
    func testMenuAndDetailUseSeparateLevelAxes() {
        for (count,available) in [(3,ChartSizing.menuHeight(screenHeight:600)),
                                  (3,ChartSizing.menuHeight(screenHeight:800)),
                                  (4,CGFloat(590-165)),(4,CGFloat(658-165))] {
            let level=ChartSizing.height(for:.level,count:count,available:available)
            let power=ChartSizing.height(for:.power,count:count,available:available)
            let ticks=ChartSizing.tickFractions(for:.level,menu:count==3,height:level)
            let labels=ticks.map { Int((100-100*$0).rounded()) }
            if count == 3 {
                XCTAssertEqual(labels,[100,80,50,30,0])
                XCTAssertEqual(ChartSizing.height(for:.battery,count:count,available:available),power)
                XCTAssertEqual(ChartSizing.y(0.4,height:level),33.4,accuracy:0.01)
            } else {
                XCTAssertEqual(labels,Array(stride(from:100,through:0,by:-10)))
            }
            let positions=ticks.map { ChartSizing.y($0,height:level) }
            for (a,b) in zip(positions,positions.dropFirst()) { XCTAssertGreaterThanOrEqual(b-a,13) }
            XCTAssertGreaterThanOrEqual(power,50)
            let used=level+CGFloat(count-1)*power+CGFloat(count)*(ChartSizing.rowHeader+ChartSizing.spacing)
            XCTAssertEqual(used+ChartSizing.timeHeight,available,accuracy:0.001)
        }
    }

    func testTopUpHighlight() async {
        await MainActor.run {
            @MainActor func highlight(_ limit:Int, _ outcome:LimitReading.Outcome, timed:Bool, connected:Bool=true) -> Bool {
                let r=LimitReading(systemLimit:limit,restoreLimit:80,checkedAt:Date(),outcome:outcome,
                    topUpExpiresAt:timed ? Date().addingTimeInterval(3600):nil,topUpReturnLimit:80,
                    mayEndTopUpAutomatically:true,mayRestoreAutomatically:true)
                return BatteryActions.highlightTopUp(r,connected:connected,problem:false)
            }
            XCTAssertFalse(highlight(80,.read,timed:false))
            XCTAssertFalse(highlight(50,.read,timed:false))
            XCTAssertFalse(highlight(100,.applied,timed:false))
            XCTAssertFalse(highlight(80,.pending,timed:true))
            XCTAssertFalse(highlight(100,.uncertain,timed:true))
            XCTAssertFalse(highlight(100,.applied,timed:true,connected:false))
            XCTAssertTrue(highlight(100,.applied,timed:true))
        }
    }

    func testSixtyPercentChartRendering() async throws {
        try await MainActor.run {
            let end=Date()
            var timeline=PowerTimeline()
            var sample: Sample?
            for index in 0...12 {
                let date=end.addingTimeInterval(Double(index-12)*300)
                let row=Sample(date:date,percent:68-index,onAC:true,charging:false,temperatureC:31.2,
                    cycles:128,millivolts:nil,milliamps:-1000,externalConnected:true,rawCurrent:nil,rawMax:nil,
                    registryUpdatedAt:date,temperatureSource:nil,systemLoadWatts:Double(27-index),inputWatts:Double(15-index),batteryWatts:-12)
                timeline.append(row,now:date)
                sample=row
            }
            let plot=MenuSnapshot(timeline:timeline,history:[],end:end,duration:3600)
            XCTAssertEqual(Set(plot.rows.map(\.segment)).count,1)
            for layout:PowerChart.Layout in [.menu,.detail] {
                let size=layout == .menu ? CGSize(width:318,height:ChartSizing.menuHeight(screenHeight:800)):CGSize(width:369,height:493)
                let graph=GraphStack(layout:layout,window:.constant(.hour),plot:plot,
                    live:PowerReadout(sample,now:end,conflict:false),limit:60)
                    .frame(width:size.width,height:size.height).padding(12)
                    .background(Color(red:0.14,green:0.15,blue:0.18)).environment(\.colorScheme,.dark)
                let image=try XCTUnwrap(ImageRenderer(content:graph).cgImage)
                XCTAssertEqual(image.height,Int(size.height)+24)
                if let directory=ProcessInfo.processInfo.environment["PIZZA_CHART_PREVIEW"] {
                    let data=try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
                    try data.write(to:URL(fileURLWithPath:directory).appendingPathComponent(layout == .menu ? "menu.png":"detail.png"))
                }
            }
        }
    }
}
