// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import PizzaCore

extension View {
    func pizzaSurface() -> some View { modifier(PizzaSurface()) }
    func pizzaButton() -> some View { buttonStyle(PizzaPill()) }
}

private struct PizzaSurface:ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content:Content) -> some View {
        let shape=RoundedRectangle(cornerRadius:17,style:.continuous)
        content.background(Color.white.opacity(scheme == .dark ? 0.07:0.48),in:shape)
            .overlay(shape.strokeBorder(.white.opacity(scheme == .dark ? 0.15:0.74),lineWidth:0.85).allowsHitTesting(false))
    }
}

struct MenuGlass:ViewModifier {
    let dark:Bool
    func body(content:Content)->some View {
        let shape=RoundedRectangle(cornerRadius:22,style:.continuous)
        content.background {
            if #available(macOS 26,*) {
                shape.fill(dark ? Color(red:0.13,green:0.15,blue:0.19).opacity(0.78):Color(red:0.91,green:0.93,blue:0.97).opacity(0.72)).glassEffect(.regular.tint(dark ? Color(red:0.105,green:0.125,blue:0.16).opacity(0.69) : Color(red:0.91,green:0.94,blue:1).opacity(0.53)),in:shape)
            } else { shape.fill(.regularMaterial) }
        }.overlay(shape.strokeBorder(.white.opacity(dark ? 0.23:0.79),lineWidth:0.8).allowsHitTesting(false))
    }
}

extension Model {
    // Preserve the full message for the status item and for accessibility.
    var menuBarWarning: String? { primaryWarning?.detail }

    private var primaryWarning: PanelNotice? {
        if let warning = ObservationWarning.allCases.first(where: observationWarnings.contains) {
            return PanelNotice(warning: warning)
        }
        if let name = runningConflict { return PanelNotice(tr("\(name) 감지 · 변경 보류")) }
        if heat.blocked { return PanelNotice(tr("온도 확인 필요 · 한도 변경 보류")) }
        if LimitChangeNotice.signalWarning(trendConflict:trendConflict, agreement:agreement, applying:applyingLimit != nil) {
            return PanelNotice(tr("충전 신호 불일치 · 점검 필요"))
        }
        #if PIZZA_NATIVE
        if let reason = protectionNotice { return reason }
        #endif
        if observationAttention || problem || sessionJournal == .invalid { return PanelNotice(tr("점검 필요 · 한도 및 복구 확인")) }
        if needsAttention && reading?.restoreLimit == nil && !busy { return PanelNotice(tr("이전 변경 기록 확인 필요")) }
        return nil
    }

    var activeIssue: PanelNotice? {
        if let warning = primaryWarning { return warning }
        if fullRequest == .requested { return PanelNotice(tr("macOS 일시 완충 중")) }
        #if PIZZA_NATIVE
        if resumeOffer != nil { return PanelNotice(tr("80% 유지 중 · 한도 확인에서 재적용 선택")) }
        #endif
        return nil
    }

    var pendingStandard:Bool { canApply && !plan.experimental && !draggingLimit && !rangeLocked }
    var ownerText:String {
        if let applyingLimit { return applyingLimit }
        if let value=confirmedLimit { return (value<80 ? "Pizza":"macOS")+"  ·  \(value)%" }
        return limitSummary
    }
}

struct QuickPanel:View {
    @ObservedObject var m:Model
    let screenHeight:CGFloat
    let show:(Int)->Void
    let close:()->Void
    @AppStorage("pizzaAppearance") private var appearance=0
    @AppStorage("pizzaDarkPopover") private var darkPopover=false
    @Environment(\.colorScheme) private var systemScheme
    private var scheme:ColorScheme {
        if appearance==1 { return .light }
        return appearance==2 || darkPopover ? .dark:systemScheme
    }
    private func icon(_ name:String,_ label:String,_ action:@escaping ()->Void)->some View {
        Button(action:action){ Image(systemName:name).font(.system(size:name=="xmark" ? 11:13,weight:.medium))
            .foregroundStyle(.secondary).frame(width:29,height:29).contentShape(Rectangle()) }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
    private var header:some View {
        HStack(spacing:0) {
            HStack(spacing:11) {
                Text("Pizza").font(.system(size:14,weight:.bold))
                HStack(spacing:4) {
                    Image(systemName:m.live.sample?.externalConnected==true ? "powerplug.fill":"battery.50percent")
                    Text(m.live.connectionLabel)
                }.font(.system(size:11.5,weight:.medium)).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading).frame(height:36)
             .overlay(MenuDragArea()).help(tr("드래그해서 이동"))
            icon("clock.arrow.circlepath",tr("기록")){show(2)}
            icon("arrow.up.left.and.arrow.down.right",tr("상세 보기")){show(5)}
            icon("gearshape",tr("설정")){show(7)}
            icon("xmark",tr("닫기"),close).keyboardShortcut(.cancelAction)
        }.padding(.leading,17).padding(.trailing,9).frame(height:43)
    }
    @ViewBuilder private var note:some View {
        if m.pendingStandard {
            HStack {
                Text(tr("수동 한도 \(m.selectedUpper)%")).font(.callout)
                Spacer()
                Button(tr("취소")){ m.syncLimitSelection(discard:true) }
                Button(tr("적용…")){ show(5); m.warning = .apply }.buttonStyle(.borderedProminent)
            }.controlSize(.small).padding(.bottom,6)
        } else if let issue=m.activeIssue {
            Button { show(5) } label:{ Label(issue.summary,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange) }
                .buttonStyle(.plain).help(issue.detail).accessibilityLabel(issue.detail).padding(.bottom,6)
        } else if m.applyingLimit != nil {
            LimitProgressView(m:m).padding(.bottom,6)
        } else if m.armedLimit || m.controlBusy || !m.displayedControlNote.isEmpty {
            let note = m.displayedControlNote.isEmpty ? PanelNotice(m.limitSummary) : m.displayedControlMessage
            Text(note.summary).foregroundStyle(.secondary).help(note.detail)
                .accessibilityLabel(note.detail).padding(.bottom,6)
        }
    }
    var body:some View {
        VStack(spacing:0) {
            header
            LimitCard(m:m).padding(.horizontal,10)
            BatteryActions(m:m,show:show).padding(.horizontal,13).frame(height:71)
            note.font(.callout).lineLimit(2).padding(.horizontal,16)
            Divider().padding(.horizontal,17)
            PowerChart(m:m,layout:.menu,window:$m.monitorWindow).frame(height:ChartSizing.menuHeight(screenHeight:screenHeight))
                .padding(.horizontal,16).padding(.vertical,7)
        }.frame(width:350).fixedSize(horizontal:false,vertical:true)
        .modifier(MenuGlass(dark:scheme == .dark)).environment(\.colorScheme,scheme)
    }
}
