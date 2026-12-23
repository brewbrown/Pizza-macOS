// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

struct LimitCheckView:View {
    @ObservedObject var m: Model
    private func value(_ title:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.headline).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                value(tr("수동 한도"),m.systemTitle)
                value(tr("전원 서비스 등록"),m.registerLabel)
                value(tr("일시 완충 요청"),m.fullRequest.label)
                value(tr("상태"),m.applyingLimit == nil ? m.agreement.label : tr("한도 적용 중"))
                Button(tr("다시 확인")){ m.refreshDesk() }.disabled(m.busy)
            }
            if m.applyingLimit != nil {
                Text(tr("macOS 전원 서비스에 변경한 한도가 등록되는지 확인하고 있습니다."))
            } else if m.agreement == .gauging {
                Text(tr("macOS가 잔량 추정을 위해 일시 완충을 요청했습니다. 새 한도 요청을 보류하고 요청 해제 후 다시 조회합니다."))
            } else if m.sessionBusy {
                Text(tr("저장값, 전원 서비스 등록과 실제 전류는 각각 확인합니다. 시스템 보정 중에는 한도를 덮어쓰지 않습니다."))
            } else if m.agreement.conflict {
                Text(tr("서로 다른 한도 또는 여러 전원 정책이 감지됐습니다. 현재 값을 덮어쓰지 않습니다.")).foregroundStyle(.orange)
            } else if m.fullRequest == .unknown {
                Text(tr("일시 완충 여부를 확인할 수 없어 실험을 보류합니다."))
            } else {
                Text(tr("Pizza와 macOS는 하나의 수동 한도를 사용합니다. 100%로 미리 바꿀 필요는 없습니다."))
            }
            if let ended=m.lastOverrideEnded {
                Text(tr("일시 완충 요청 해제 관측  ") + ended.pizzaFormatted(date:.abbreviated,time:.shortened) + tr("  ·  보정 완료 여부는 미확인"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
            .padding(13).background(.teal.opacity(0.075),in:RoundedRectangle(cornerRadius:13))
    }
}


enum LimitScale {
    static func label(selected:Int, draft:Int?, confirmed:Int?, pending:Bool, topUp:Bool) -> String {
        if let draft { return "\(draft)%" }
        if topUp { return tr("1회 완충  100%") }
        if pending { return tr("목표 \(selected)% · 확인 중") }
        guard let confirmed else { return tr("목표  \(selected)%") }
        return confirmed == selected ? "\(selected)%" : "\(confirmed)%  →  \(selected)%"
    }

    static func thumbOrigin(_ n:Int, width:CGFloat, thumb:CGFloat) -> CGFloat {
        min(max(0,width-thumb-2.5),max(2.5,center(n,width:width)-thumb/2))
    }

    static func center(_ n:Int, width:CGFloat) -> CGFloat {
        14 + max(0,width-28) * CGFloat(n-50) / 50
    }
    static func selection(at x:CGFloat,width:CGFloat,managed:Bool) -> Int {
        let fraction = max(0,min(1,(x-14)/max(1,width-28)))
        let level = 50 + 5 * Int((fraction*10).rounded())
        return managed ? min(80,level) : level
    }
}

struct LimitCard:View {
    @ObservedObject var m:Model
    @ViewState private var draft:Int?
    @Environment(\.colorScheme) private var scheme
    private var n:Int { draft ?? m.selectedUpper }
    private var locked:Bool { m.rangeLocked || m.reading?.topUpExpiresAt != nil }
    private var color:Color { scheme == .dark ? Color(red:0.16,green:0.59,blue:1) : Color(red:0.09,green:0.42,blue:0.9) }
    private var value:String {
        if draft == nil, let applying=m.applyingLimit {
            if m.limitNotice?.target == 80 && n < 80 { return tr("목표 \(n)% · 80% 복원 중") }
            return applying
        }
        return LimitScale.label(selected:m.selectedUpper,draft:draft,confirmed:m.confirmedLimit,
                         pending:m.controlBusy || m.waiting || m.armedLimit,topUp:m.reading?.topUpExpiresAt != nil)
    }

    private func commit(_ level:Int) {
        draft=nil
        m.draggingLimit=false
        guard !locked, level != m.selectedUpper else { return }
        m.changePlan(LimitPlan(upper:level))
        #if PIZZA_NATIVE
        m.commitLimit()
        #endif
    }
    private func zone(_ label:String,active:Bool) -> some View {
        VStack(spacing:5) {
            Capsule().fill(active ? color : Color.secondary.opacity(0.25)).frame(height:1.5)
            Text(label).font(.system(size:11.5,weight:active ? .semibold : .medium))
                .foregroundStyle(active ? (scheme == .dark ? Color.cyan : Color.blue) : Color.secondary)
        }.frame(maxWidth:.infinity)
    }
    private var lowRangeLabel:String {
        #if PIZZA_NATIVE
        return "Pizza"
        #else
        return tr("미리보기")
        #endif
    }
    private var track:some View {
        GeometryReader { geo in
            let w=geo.size.width
            let x=LimitScale.center(n,width:w)
            let thumb:CGFloat=draft == nil ? 23:48
            let cut=LimitScale.center(80,width:w)-(w-28)/20
            VStack(spacing:9) {
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.2:0.14))
                    Capsule().fill(color).frame(width:x+14)
                    if n != 80 {
                        Path { p in
                            let marker=LimitScale.center(80,width:w)
                            p.move(to:CGPoint(x:marker,y:6))
                            p.addLine(to:CGPoint(x:marker,y:22))
                        }.stroke(n>80 ? .white.opacity(0.8) : .secondary,style:StrokeStyle(lineWidth:1,dash:[2,1]))
                    }
                    Capsule().fill(.white).frame(width:thumb,height:23)
                        .overlay {
                            if let draft {
                                Text("\(draft)%").font(.system(size:13,weight:.bold)).monospacedDigit()
                                    .foregroundStyle(Color.black)
                            }
                        }
                        .shadow(color:.black.opacity(0.15),radius:1,y:1)
                        .offset(x:LimitScale.thumbOrigin(n,width:w,thumb:thumb))
                        .allowsHitTesting(false)
                }.frame(height:28).contentShape(Rectangle())
                 .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                     guard !locked else { return }
                     m.draggingLimit=true
                     draft=LimitScale.selection(at:drag.location.x,width:w,managed:m.managedTarget != nil)
                 }.onEnded { drag in
                     commit(LimitScale.selection(at:drag.location.x,width:w,managed:m.managedTarget != nil))
                 })
                HStack(spacing:8) {
                    zone(lowRangeLabel + "  50–75%",active:n<80).frame(width:max(0,cut-4))
                    zone("macOS  80–100%",active:n>=80)
                }
            }
        }.frame(height:58)
        .opacity(locked ? 0.67:1).disabled(locked)
        .accessibilityElement(children:.ignore).accessibilityLabel(tr("충전 한도"))
        .accessibilityValue("\(n)%, \(n<80 ? lowRangeLabel : "macOS")")
        .accessibilityAdjustableAction { direction in
            let next=n+(direction == .increment ? 5:-5)
            if LimitPlan.choices.contains(next), m.managedTarget==nil || next<=80 { commit(next) }
        }
        .onDisappear { if draft != nil { draft=nil; m.draggingLimit=false } }
        #if PIZZA_NATIVE
        .help(m.managedTarget != nil ? tr("80%로 복원한 후 85~100%를 선택할 수 있습니다.") : tr("5% 단위로 조절합니다. 50~75%는 놓으면 적용을 요청하며 전원 연결 중에도 방전될 수 있습니다."))
        #else
        .help(tr("단축어로는 80~100%만 5% 단위로 적용할 수 있습니다. 50~75%는 미리보기 전용입니다."))
        #endif
    }

    var body:some View {
        HStack { 
            VStack(spacing:6) {
                HStack(spacing:11) {
                    Text(m.live.percent).font(.system(size:22,weight:.semibold)).monospacedDigit()
                    let flow = m.awaitingCurrent ? PanelNotice(tr("전류 확인 중")) : m.flowNotice
                    let status = Text(flow.summary).foregroundStyle(.secondary)
                        .help(flow.detail).accessibilityLabel(flow.detail)
                    if !m.awaitingCurrent, let power = m.live.battery {
                        let watts = Text(PowerReadout.watts(power,signed:true)).monospacedDigit().fontWeight(.medium)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing:5) { status; watts }.fixedSize(horizontal:true, vertical:false)
                            VStack(alignment:.leading,spacing:0) { status; watts }.font(.caption)
                        }
                    } else {
                        status
                    }
                    Spacer(minLength:2)
                    Label(m.live.temperature,systemImage:"thermometer.medium").foregroundStyle(.secondary)
                        .monospacedDigit().help(m.live.temperatureLabel)
                }.frame(height:29)
                HStack {
                    Text(draft == nil ? tr("충전 한도"):tr("충전 한도 조절 중")).fontWeight(.medium)
                    Spacer()
                    Text(value).font(.system(size:draft == nil ? 14:17,weight:.semibold)).monospacedDigit()
                        .foregroundStyle(draft == nil ? Color.primary : (scheme == .dark ? .cyan : color))
                        .help(m.limitSummary)
                }.frame(height:19)
                track
            }
        }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,14).frame(height:141).pizzaSurface()
    }
}
