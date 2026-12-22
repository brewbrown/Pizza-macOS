// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

/// A single snapshot serves all charts. Values stay in their original units
/// until rendering. Time gaps remain empty, including sleep and restarts.
struct MenuSnapshot: Sendable {
    let end: Date
    let duration: Int
    let rows: [PowerPoint]
    let watts: Int
    let batteryRange: Double
    let temperatureRange: ClosedRange<Double>
    let labels: [String]

    init(timeline: PowerTimeline, history: [HistoryPoint], end: Date, duration: Int) {
        self.end = end
        self.duration = duration
        let start = end.addingTimeInterval(-Double(duration))
        let points = timeline.points(since:start, now:end, history:history)
        rows = points
        let peak = points.reduce(0.0) { max($0, $1.inputWatts ?? 0, $1.systemLoadWatts ?? 0) }
        watts = max(10, Int(ceil(peak / 10)) * 10)
        let peakBattery = points.reduce(0.0) { max($0,abs($1.batteryWatts ?? 0)) }
        batteryRange=max(10,ceil(peakBattery/10)*10)
        let temp=points.compactMap(\.temperatureC)
        let bottom=min(25,floor((temp.min() ?? 25)/5)*5)
        let top=max(45,ceil((temp.max() ?? 45)/5)*5)
        temperatureRange=bottom...top
        let count = duration == 86400 ? 4 : 3
        let calendar = Calendar.current
        labels = (0...count).map { i in
            let date = start.addingTimeInterval(Double(i * duration / count))
            let t = calendar.dateComponents([.hour,.minute], from:date)
            return String(format:"%02d:%02d",t.hour ?? 0,t.minute ?? 0)
        }
    }

    enum Signal:String {
        case input="어댑터 입력", load="Mac 소비 전력", level="배터리 잔량", battery="배터리 전력", temperature="온도"
        func value(_ point:PowerPoint) -> Double? {
            switch self {
            case .input:point.inputWatts
            case .load:point.systemLoadWatts
            case .battery:point.batteryWatts
            case .temperature:point.temperatureC
            case .level:Double(point.percent)
            }
        }
    }
    func range(_ signal:Signal) -> ClosedRange<Double> {
        switch signal {
        case .level:0...100
        case .temperature:temperatureRange
        case .battery:(-batteryRange)...batteryRange
        default:0...Double(watts)
        }
    }
    func nearest(to date:Date) -> PowerPoint? {
        var l=0,r=rows.count
        while l<r {
            let i=(l+r)/2
            if rows[i].date<date { l=i+1 } else { r=i }
        }
        let pair=rows[max(0,l-1)..<min(rows.count,l+1)]
        guard let match=pair.min(by:{ abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) })
        else { return nil }
        // On a connected line the closest real reading may be up to three minutes away.
        if pair.count == 2, pair.first?.segment == pair.last?.segment { return match }
        guard abs(match.date.timeIntervalSince(date)) <= 90 else { return nil }
        return match
    }

    /// Keep individual segments, including isolated points. Draw each series
    /// as one path instead of creating one SwiftUI view per sample.
    func trace(_ signal: Signal, size: CGSize) -> (line:Path, area:Path, dots:Path) {
        var line = Path(), area = Path(), dots = Path()
        var previous: CGPoint?
        var firstX: CGFloat = 0
        var segment: Int?
        let height = size.height - 6, width = size.width - 6
        let domain=range(signal)
        let scale=domain.upperBound-domain.lowerBound
        func closeRun() {
            guard let last = previous else { return }
            if signal == .level {
                area.addLine(to:CGPoint(x:last.x,y:height+3))
                area.addLine(to:CGPoint(x:firstX,y:height+3))
                area.closeSubpath()
            }
            if firstX == last.x {
                let r: CGFloat = signal == .load ? 1.4 : 2
                dots.addEllipse(in:CGRect(x:last.x-r,y:last.y-r,width:r*2,height:r*2))
            }
            previous = nil
        }
        for row in rows {
            if row.segment != segment { closeRun(); segment = row.segment }
            guard let value=signal.value(row) else { closeRun(); continue }
            let p = CGPoint(x:3 + width * (1 + row.date.timeIntervalSince(end) / Double(duration)),
                            y:3 + height * (1 - (value-domain.lowerBound) / scale))
            if previous != nil {
                if signal == .level { area.addLine(to:p) }
                line.addLine(to:p)
            } else {
                firstX = p.x
                line.move(to:p)
                if signal == .level { area.move(to:p) }
            }
            previous = p
        }
        closeRun()
        return (line, area, dots)
    }
}

