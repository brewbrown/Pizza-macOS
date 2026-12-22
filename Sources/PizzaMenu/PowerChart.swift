// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

enum PlotWindow:Int,CaseIterable {
    case quarterHour=900, hour=3600, sixHours=21600, day=86400
    var title:String {
        switch self { case .quarterHour:tr("15분"); case .hour:tr("1시간"); case .sixHours:tr("6시간"); case .day:tr("24시간") }
    }
}

enum PlotMode:String,CaseIterable {
    case power="전력", battery="배터리 전력", level="잔량", temperature="온도"
    var signals:[MenuSnapshot.Signal] {
        switch self { case .power:[.input,.load];case .battery:[.battery];case .temperature:[.temperature];case .level:[.level] }
    }
}

struct PeriodChoice:View {
    @Binding var window:PlotWindow
    var body:some View {
        PizzaSegments(title:tr("표시 기간"),values:PlotWindow.allCases,selected:$window){$0.title}
    }
}

private struct ChartKey:Equatable {
    let window:PlotWindow
    let last:Date?
    let count:Int
    let recorded:Date?
    let active:Bool
}

struct PowerChart:View {
    enum Layout:Equatable { case menu,detail,history(PlotMode) }
    @ObservedObject var m:Model
    let layout:Layout
    @Binding var window:PlotWindow
    @ViewState private var snapshot:MenuSnapshot?
    private var historyOnly:Bool { if case .history=layout { return true }; return false }
    var body:some View {
        let rows=m.history.points
        let key=ChartKey(window:window,last:m.sample?.date,count:rows.count,recorded:rows.last?.date,active:layout != .menu || m.menuVisible)
        let plot=snapshot?.duration==window.rawValue ? snapshot:nil
        GraphStack(layout:layout,window:$window,plot:plot,live:m.live,
                   limit:historyOnly ? nil : m.confirmedLimit)
            .task(id:key) {
                guard key.active else { snapshot=nil;return }
                let timeline=historyOnly ? PowerTimeline() : m.timeline
                let end=Date()
                let result=await Task.detached(priority:.userInitiated) {
                    MenuSnapshot(timeline:timeline,history:rows,end:end,duration:key.window.rawValue)
                }.value
                if !Task.isCancelled { snapshot=result }
            }
    }
}

struct GraphStack:View {
    typealias Signal=MenuSnapshot.Signal
    let layout:PowerChart.Layout
    @Binding var window:PlotWindow
    let plot:MenuSnapshot?
    let live:PowerReadout
    let limit:Int?
    private var limitColor:Color {
        scheme == .dark ? Color(red:0.37,green:0.73,blue:1) : Color(red:0,green:0.35,blue:0.77)
    }
    @ViewState private var cursor:CGFloat?
    @Environment(\.colorScheme) private var scheme
    private var small:Bool { layout == .menu }
    private var modes:[PlotMode] {
        switch layout {
        case .menu:[.power,.battery,.level]
        case .detail:[.power,.level,.battery,.temperature]
        case .history(let mode):[mode]
        }
    }
    private var selected:PowerPoint? {
        guard let plot else { return nil }
        if let cursor { return plot.nearest(to:plot.end.addingTimeInterval((Double(cursor)-1)*Double(plot.duration))) }
        return plot.rows.last
    }
    private func tint(_ s:Signal) -> Color {
        let dark=scheme == .dark
        switch s {
        case .input:return dark ? Color(red:0.35,green:0.78,blue:1) : .blue
        case .load,.temperature:return dark ? Color(red:1,green:0.68,blue:0.36) : Color(red:0.79,green:0.34,blue:0.04)
        case .level:return dark ? Color(red:0.33,green:0.87,blue:0.61) : Color(red:0,green:0.52,blue:0.32)
        case .battery:return dark ? Color(red:0.85,green:0.65,blue:1) : .purple
        }
    }
    private func reading(_ s:Signal)->String {
        if cursor == nil && modes.count>1 {
            switch s {
            case .temperature:return live.temperature
            case .level:return live.percent
            case .battery:return PowerReadout.watts(live.battery,signed:true)
            case .load:return PowerReadout.watts(live.load)
            case .input:return PowerReadout.watts(live.input)
            }
        }
        guard let row=selected, let v=s.value(row) else { return "—" }
        if s == .level { return "\(row.percent)%" }
        if s == .temperature { return String(format:"%.1f°C",v) }
        return PowerReadout.watts(v,signed:s == .battery)
    }
    private func legend(_ s:Signal)->some View {
        HStack(spacing:5) {
            Circle().fill(tint(s)).frame(width:6,height:6)
            Text(PizzaLanguage.current.label(s.rawValue)).foregroundStyle(.secondary)
            Text(reading(s)).monospacedDigit().fontWeight(.semibold)
        }.accessibilityElement(children:.combine)
        .help(s == .temperature ? live.temperatureLabel : s == .battery ? tr("양의 전력은 충전, 음의 전력은 방전입니다.") : s == .load ? tr("Mac 소비 전력 추정값") : PizzaLanguage.current.label(s.rawValue))
    }
    private func heading(_ mode:PlotMode)->some View {
        HStack(spacing:small ? 10:17) {
            ForEach(mode.signals,id:\.self){ legend($0) }
            Spacer(minLength:0)
            if mode == .level, let limit {
                HStack(spacing:5) {
                    Path { path in
                        path.move(to:CGPoint(x:0,y:2))
                        path.addLine(to:CGPoint(x:19,y:2))
                    }.stroke(style:StrokeStyle(lineWidth:1.5,dash:[4,3])).frame(width:19,height:4)
                    Text(tr("현재 한도 \(limit)%")).monospacedDigit().fontWeight(.medium)
                }.foregroundStyle(limitColor)
            }
            if small && mode == .battery {
                let watts = cursor == nil ? live.battery : selected?.batteryWatts
                if let watts {
                    Text(watts > 0 ? tr("충전 (+)") : watts < 0 ? tr("방전 (−)") : tr("전류 0 mA"))
                        .foregroundStyle(.secondary)
                }
            }
            if small && mode == .power {
                Menu {
                    Picker(tr("표시 기간"),selection:$window) {
                        ForEach(PlotWindow.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing:3) { Text(window.title); Image(systemName:"chevron.down").font(.caption2) }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("표시 기간"))
            } else if mode == modes.first && cursor != nil {
                Text(selected?.date.pizzaFormatted(date:.omitted,time:.standard) ?? tr("측정값 없음")).foregroundStyle(.secondary).font(.caption)
            }
        }.lineLimit(1).minimumScaleFactor(0.75).font(.system(size:small ? 12:13)).frame(height:17)
    }
    private func axis(_ value:Double,_ s:Signal)->String {
        String(format:value.rounded()==value ? "%.0f":"%.1f",value)+(s == .level ? "%" : s == .temperature ? "°C":" W")
    }
    private var divisions:Int { small && window != .day ? 3:4 }
    private func graph(_ mode:PlotMode,height:CGFloat)->some View {
        let ticks=ChartSizing.tickFractions(for:mode,menu:small,height:height)
        let signal=mode.signals[0]
        let domain=plot?.range(signal) ?? (signal == .temperature ? 25...45 : signal == .battery ? -10...10 : signal == .level ? 0...100 : 0...20)
        let low=domain.lowerBound, high=domain.upperBound
        return HStack(spacing:4) {
            Canvas { context,size in
                let w=max(0,size.width-6),h=max(0,size.height-6)
                var grid=Path()
                for i in 0...divisions {
                    let x=3+w*CGFloat(i)/CGFloat(divisions)
                    grid.move(to:CGPoint(x:x,y:3));grid.addLine(to:CGPoint(x:x,y:h+3))
                }
                for ratio in ticks {
                    let y=3+h*ratio
                    grid.move(to:CGPoint(x:3,y:y));grid.addLine(to:CGPoint(x:w+3,y:y))
                }
                context.stroke(grid,with:.color(.primary.opacity(0.17)),style:StrokeStyle(lineWidth:0.7,dash:[2,2]))
                if mode == .battery {
                    var zero=Path()
                    zero.move(to:CGPoint(x:3,y:3+h/2))
                    zero.addLine(to:CGPoint(x:3+w,y:3+h/2))
                    context.stroke(zero,with:.color(.secondary.opacity(0.55)),lineWidth:0.8)
                }
                if mode == .level, let limit {
                    let y=3+h*CGFloat(100-limit)/100
                    var guide=Path()
                    guide.move(to:CGPoint(x:3,y:y))
                    guide.addLine(to:CGPoint(x:w+3,y:y))
                    context.stroke(guide,with:.color(limitColor.opacity(0.85)),
                                   style:StrokeStyle(lineWidth:1.25,dash:[5,4]))
                }
                guard let plot else { return }
                var empty=true
                for s in mode.signals {
                    let trace=plot.trace(s,size:size)
                    if !trace.line.isEmpty || !trace.dots.isEmpty { empty=false }
                    let c=tint(s)
                    if s == .level {
                        context.fill(trace.area,with:.linearGradient(Gradient(colors:[c.opacity(0.28),c.opacity(0.02)]),startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
                    }
                    context.stroke(trace.line,with:.color(c),style:StrokeStyle(lineWidth:s == .input ? 2.8 : s == .load ? 1.35 : 1.75,lineCap:.round,lineJoin:.round))
                    context.fill(trace.dots,with:.color(c))
                }
                if empty {
                    context.draw(Text(tr("측정값 없음")).font(.caption).foregroundColor(.secondary),at:CGPoint(x:size.width/2,y:size.height/2))
                }
                if let cursor {
                    let x=3+w*cursor
                    var rule=Path()
                    rule.move(to:CGPoint(x:x,y:2)); rule.addLine(to:CGPoint(x:x,y:h+4))
                    context.stroke(rule,with:.color(.secondary),lineWidth:0.8)
                    if let selected {
                        for s in mode.signals {
                            guard let v=s.value(selected) else { continue }
                            let y=3+h*CGFloat((high-v)/(high-low))
                            context.fill(Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6)),with:.color(tint(s)))
                        }
                    }
                }
            }.contentShape(Rectangle()).onContinuousHover { phase in
                switch phase {
                case .active(let point): cursor=max(0,min(1,(point.x-3)/max(1,chartWidth-6)))
                case .ended: cursor=nil
                }
            }.onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) { chartWidth=$0 }
            .padding(.vertical,ChartSizing.inset-3)
            tickLabels(mode,low:low,high:high,ticks:ticks,height:height)
        }.accessibilityElement(children:.ignore).accessibilityLabel(PizzaLanguage.current.label(mode.rawValue)+tr(" 그래프"))
        .accessibilityValue(mode.signals.map{ PizzaLanguage.current.label($0.rawValue)+" "+reading($0) }.joined(separator:", ")
                            + (mode == .level ? limit.map { tr(", 현재 한도 \($0)%") } ?? "" : ""))
    }
    private func tickLabels(_ mode:PlotMode,low:Double,high:Double,ticks:[Double],height:CGFloat)->some View {
        let fontSize:CGFloat = small || (ticks.count == 11 && height < 154) ? 10.5:11.5
        return ZStack {
            ForEach(ticks,id:\.self) { ratio in
                let value = high - (high-low)*ratio
                let active = mode == .level && limit == Int(value) && value.rounded() == value
                Text(axis(value,mode.signals[0]))
                    .font(.system(size:fontSize,weight:active ? .bold:.regular)).monospacedDigit()
                    .foregroundStyle(active ? limitColor:Color.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width:ChartSizing.axisWidth,alignment:.trailing)
                    .position(x:ChartSizing.axisWidth/2,y:ChartSizing.y(ratio,height:height))
            }
        }.frame(width:ChartSizing.axisWidth,height:height)
    }
    @ViewState private var chartWidth:CGFloat=260
    private func clock(_ date:Date)->String {
        let c=Calendar.current.dateComponents([.hour,.minute],from:date)
        return String(format:"%02d:%02d",c.hour ?? 0,c.minute ?? 0)
    }
    private var times:some View {
        GeometryReader { geo in
            if let plot {
                ForEach(0...divisions,id:\.self) { i in
                    let ratio=CGFloat(i)/CGFloat(divisions)
                    let time=plot.end.addingTimeInterval((Double(ratio)-1)*Double(plot.duration))
                    Text(i==divisions ? tr("현재"):clock(time))
                        .font(.system(size:small ? 10.5:11)).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize().position(x:max(16,min(geo.size.width-14,3+(geo.size.width-6)*ratio)),y:7)
                }
            }
        }.padding(.trailing,ChartSizing.axisWidth+4).frame(height:ChartSizing.timeHeight)
    }
    var body:some View {
        GeometryReader { geo in
            VStack(spacing:ChartSizing.spacing) {
                ForEach(modes,id:\.self) { mode in
                    let height=ChartSizing.height(for:mode,count:modes.count,available:geo.size.height)
                    VStack(spacing:ChartSizing.spacing) {
                        heading(mode)
                        graph(mode,height:height).frame(height:height)
                    }
                }
                times
            }
        }
    }
}
