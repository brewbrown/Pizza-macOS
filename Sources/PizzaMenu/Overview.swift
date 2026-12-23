// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import PizzaCore

extension Model {
    var live:PowerReadout { PowerReadout(sample,now:Date(),conflict:trendConflict) }
    var discharging:Bool { (live.sample?.milliamps ?? 0) < 0 && live.sample?.charging == false }
    var stateTint:Color { observationAttention || heat.blocked || problem ? .red : discharging ? .orange : live.flow == .charging ? .blue : live.flow == .idle || live.flow == .full ? .green : .secondary }
    var flowTitle:String {
        if discharging { return tr("방전 중") }
        if live.flow == .idle { return tr("충전 정지") }
        return live.mode
    }
    var flowNotice: PanelNotice {
        PanelNotice.flow(flowTitle, unconfirmed: live.flow == .current && !discharging)
    }
    var confirmedLimit:Int? {
        guard connected, !problem, !waiting, let reading, (0...330).contains(Date().timeIntervalSince(reading.checkedAt)), registration == .limit(reading.systemLimit),
              let registeredAt, (0...330).contains(Date().timeIntervalSince(registeredAt)), fullRequest == .notObserved else { return nil }
        return reading.systemLimit
    }
    var limitSummary:String {
        if let applyingLimit { return applyingLimit }
        if fullRequest == .requested { return tr("macOS 일시 완충 중") }
        if armedLimit { return tr("\(selectedUpper)% 적용 대기") }
        if agreement.conflict { return tr("저장값과 실제 한도 불일치") }
        if controlBusy { return tr("도우미 확인 중") }
        guard let n=confirmedLimit else { return tr("실제 한도 확인 중") }
        if let target=managedTarget, target != n { return tr("현재 \(n)% · \(target)% 유지 대기") }
        if n==selectedUpper { return tr("\(n)% 적용 중") }
        return tr("현재 \(n)% · 선택한 목표 미적용")
    }
    var barIcon:String {
        if discharging { return "arrow.down.circle.fill" }
        switch live.flow {
        case .charging: return "bolt.fill"
        case .idle,.full: return "powerplug.fill"
        case .missing,.conflict: return "questionmark.circle"
        default: return "battery.50percent"
        }
    }
    var systemTitle:String {
        guard connected, !waiting, let reading else { return waiting ? tr("확인 중") : tr("미확인") }
        return "\(reading.systemLimit)%"
    }
}

struct BuildVersionLabel: View {
    private var label: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return tr("버전 정보 없음") }
        return "Pizza  \(version)  (\(build))"
    }

    var body: some View {
        Text(label)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .help(tr("현재 실행 중인 Pizza의 버전과 빌드입니다."))
    }
}


struct BatteryActions:View {
    @ObservedObject var m:Model
    var show:(Int)->Void
    @ViewState private var discharge=false
    @Environment(\.colorScheme) private var scheme
    private var full:Bool { m.reading?.topUpExpiresAt != nil }
    static func highlightTopUp(_ reading:LimitReading?,connected:Bool,problem:Bool) -> Bool {
        guard let reading else { return false }
        return connected && !problem && reading.topUpExpiresAt != nil &&
               reading.outcome == .applied && reading.systemLimit == 100
    }
    private var choices:[Int] {
        LimitCatalog.trialLevels.filter { $0 < (m.live.sample?.percent ?? 0) && $0 != m.managedTarget }
    }
    private func action(_ title:String,_ symbol:String,highlighted:Bool=false,disabled:Bool,run:@escaping ()->Void) -> some View {
        Button(action:run) {
            VStack(spacing:5) {
                Image(systemName:symbol).font(.system(size:16,weight:.medium))
                    .foregroundColor(highlighted ? .white : .primary)
                    .frame(width:37,height:37)
                    .background(highlighted ? Color.blue : Color.white.opacity(scheme == .dark ? 0.16:0.94),in:Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.21)))
                    .shadow(color:.black.opacity(0.07),radius:1,y:1)
                Text(title).font(.system(size:12,weight:.medium))
            }.frame(maxWidth:.infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.59:1)
    }
    private func restore() {
        if m.sessionJournal != .absent {
            #if PIZZA_NATIVE
            if m.controlInstalled, case .record(let r)=m.sessionJournal, r.phase != .external {
                m.sendControl(.restore); return
            }
            #endif
            show(5); m.warning = .recoverSession
        } else {
            m.armedLimit=false
            m.changePlan(LimitPlan(upper:80))
            if m.canApply { show(5);m.warning = .apply }
            else if m.confirmedLimit != 80 { show(5) }
        }
    }
    var body:some View {
        HStack(spacing:0) {
            action(full ? tr("완충 종료"):tr("1회 완충"),"bolt.fill",highlighted:Self.highlightTopUp(m.reading,connected:m.connected,problem:m.problem),
                   disabled:full ? m.waiting || !m.connected || m.runningConflict != nil : !m.canTopUp || m.armedLimit) {
                m.perform(full ? .endFull : .beginFull)
            }.help(full ? tr("직전 한도로 복귀") : tr("80% 미만은 먼저 80%로 복원하세요. 일반 한도에서 최대 \(m.topHours)시간 동안 100% 충전을 허용합니다."))
            #if PIZZA_NATIVE
            let targetAction = m.armedLimit ? tr("예약 취소") : tr("방전")
            #else
            let targetAction = tr("미리보기")
            #endif
            action(targetAction,"arrow.down.to.line",
                   disabled:!m.armedLimit && (m.rangeLocked || full || choices.isEmpty)) {
                if m.armedLimit { m.armedLimit=false; m.syncLimitSelection(discard:true); m.controlNote="" }
                else { discharge=true }
            }.popover(isPresented:$discharge) {
                VStack(alignment:.leading,spacing:10) {
                    #if PIZZA_NATIVE
                    Text(m.live.sample?.externalConnected==true ? tr("방전 목표") : tr("전원 연결 후 방전 예약")).font(.headline)
                    Text(tr("현재 잔량보다 낮은 목표를 선택하세요. 어댑터를 연결한 상태에서도 방전될 수 있습니다.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    #else
                    Text(tr("목표 미리보기")).font(.headline)
                    Text(tr("현재 잔량보다 낮은 목표를 선택하세요. 선택한 값만 저장되며 충전 한도는 바뀌지 않고 방전도 시작되지 않습니다.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    #endif
                    HStack {
                        ForEach(choices,id:\.self) { level in
                            Button("\(level)%") {
                                discharge=false
                                guard !m.rangeLocked,choices.contains(level) else { return }
                                m.changePlan(LimitPlan(upper:level))
                                #if PIZZA_NATIVE
                                m.commitLimit()
                                #else
                                show(5)
                                #endif
                            }
                        }
                    }.controlSize(.small)
                }.padding(16).frame(minWidth:280,maxWidth:390)
            }
            action(tr("80% 복원"),"arrow.counterclockwise",
                   disabled:full || m.sessionCommand != nil || (m.sessionJournal == .absent && (m.rangeLocked || (m.confirmedLimit==80 && !m.armedLimit && m.selectedUpper==80)))) { restore() }
        }.disabled(m.busy || m.controlBusy).frame(height:63)
    }
}

enum InfoPage:String,Identifiable {
    case guide="한도 안내", status="한도 관리 및 복구", run="이번 실행", helper="충전 도우미", auto="50% 자동 재적용"
    var id:String { rawValue }
}

struct Overview:View {
    @ObservedObject var m:Model
    @Binding var page:InfoPage?
    private var power:String {
        m.live.connectionLabel + (m.live.sample?.externalConnected == true ? (m.live.sample?.adapterWatts.map{" · \($0) W"} ?? ""):"")
    }
    private func info(_ symbol:String,_ label:String,_ value:String,_ destination:InfoPage?=nil, showChevron:Bool=false)->some View {
        Button { if let destination { page=destination } } label:{
            HStack(spacing:7) {
                Image(systemName:symbol).frame(width:17).foregroundStyle(.secondary)
                Text(label).fontWeight(.medium)
                Spacer(minLength:5)
                Text(value).foregroundStyle(.secondary).monospacedDigit()
                if showChevron { Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).lineLimit(1).minimumScaleFactor(0.77).accessibilityElement(children:.combine)
    }
    private var details:some View {
        let minutes=Int(m.desk.acSeconds/60)
        return VStack(spacing:0) {
            info("powerplug.fill",tr("전원"),power,.run)
            Divider()
            info("arrow.triangle.2.circlepath",tr("사이클 수"),m.live.sample?.cycles.map{tr("\($0)회")} ?? "—",.run)
            Divider()
            info("battery.75percent",m.confirmedLimit != nil && m.applyingLimit == nil ? tr("관리 주체") : tr("한도 상태"),m.ownerText,.status)
            Divider()
            info("clock",tr("이번 실행"),tr("어댑터 사용  \(minutes/60)시간 \(minutes%60)분"),.run,showChevron:true)
        }.padding(.horizontal,13).pizzaSurface()
    }
    var body:some View {
        HStack(spacing:17) {
            VStack(spacing:9) {
                LimitCard(m:m)
                BatteryActions(m:m){ m.tab=$0 }
                if m.pendingStandard {
                    HStack {
                        Button(tr("취소")){ m.syncLimitSelection(discard:true) }
                        Spacer()
                        Button(tr("\(m.selectedUpper)% 적용…")){ m.warning = .apply }.buttonStyle(.borderedProminent)
                    }.controlSize(.small)
                } else if !m.connected && !m.busy {
                    Button(tr("한도 다시 확인")){ m.discover() }.controlSize(.small)
                } else if m.reading?.topUpExpiresAt != nil || m.controlBusy || m.armedLimit || m.trial.started {
                    Button { page = .status } label: {
                        Text(m.reading?.topUpExpiresAt.map{tr("완충 종료 예정  ")+$0.pizzaFormatted(date:.omitted,time:.shortened)} ?? m.limitSummary)
                    }.buttonStyle(.plain).font(.callout)
                }
                details.frame(minHeight:116,maxHeight:.infinity)
                HStack(spacing:9) {
                    Button { page = .guide } label:{ Text(tr("한도 안내")).foregroundStyle(.blue).frame(maxWidth:.infinity) }
                    Button { m.diagnosticOpen=true } label:{ Text(tr("배터리 진단")).frame(maxWidth:.infinity) }
                    Button { page = .status } label:{ Text(tr("한도 확인")).frame(maxWidth:.infinity) }
                }.pizzaButton().controlSize(.regular)
            }.frame(width:318)
            Divider()
            VStack(spacing:13) {
                HStack(spacing:4) {
                    Text(tr("모니터링")).font(.headline)
                    Spacer(minLength:2)
                    PeriodChoice(window:$m.monitorWindow).frame(maxWidth:225)
                }.frame(height:28)
                PowerChart(m:m,layout:.detail,window:$m.monitorWindow)
            }
        }
    }
}
