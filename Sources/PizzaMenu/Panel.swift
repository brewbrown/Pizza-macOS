// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import PizzaCore

struct Panel: View {
    @ObservedObject var m: Model
    let showCompact: () -> Void
    @ViewState private var page:InfoPage?
    @Environment(\.colorScheme) private var scheme
    private var pressure: String {
        switch m.heat.state {
        case .normal: tr("정상")
        case .warm: tr("약간 높음")
        case .serious: tr("높음")
        case .critical: tr("매우 높음")
        case .cooling: tr("안정화 중")
        case .unknown: tr("미확인")
        }
    }
    private func metric(_ label:String, _ value:String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.body,design:.rounded).weight(.medium))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.79)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func watts(_ n:Double?) -> String {
        n.map { String(format:"%.1f W",$0) } ?? "—"
    }
    private var diagnostics:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(tr("전원과 온도")).font(.headline)
            HStack {
                Label(m.live.temperatureLabel,systemImage:"thermometer.medium")
                Text(m.live.temperature).font(.title2.weight(.semibold)).foregroundStyle(.teal)
                Spacer()
                Text(m.live.temperatureValue == nil ? tr("최근 유효한 측정이 없습니다.") : tr("온도 센서 최근 갱신값")).foregroundStyle(.secondary)
            }
            Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:10) {
                GridRow {
                    metric(tr("어댑터 정격"),m.live.sample?.adapterWatts.map { "\($0) W" } ?? "—")
                    metric(tr("배터리 전력"),watts(m.live.battery))
                    metric(tr("시스템 열 상태"),pressure)
                }
                GridRow {
                    metric(tr("전압"),m.live.sample?.millivolts.map { String(format:"%.2f V",Double($0)/1000) } ?? "—")
                    metric(tr("전류"),m.live.sample?.milliamps.map { "\($0) mA" } ?? "—")
                    metric(tr("원시 용량 비율"),m.live.sample?.rawRatioPercent.map { String(format:"%.1f%%",$0) } ?? "—")
                }
            }
            Text(tr("어댑터 정격과 측정 입력은 서로 다릅니다. 팩 추정 온도는 표시용입니다. 시스템 열 상태가 높으면 새 설정을 보류하고, 회복 후 5분간 기다립니다."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            LimitCheckView(m:m)
            DeskView(m:m)
            if m.problem || m.needsAttention { Text(m.message).foregroundStyle(.orange) }
        }
    }
    private var diagnosticSheet:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(tr("진단 정보"),systemImage:"stethoscope").font(.title2.bold())
                Spacer()
                Button(tr("점검 기록 보기")){
                    let path=PizzaPaths.observations
                    do {
                        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
                        NSWorkspace.shared.open(path)
                    } catch { NSAlert(error:error).runModal() }
                }
                Button(tr("닫기")){ m.diagnosticOpen=false }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView { diagnostics.padding(.trailing,8) }
        }.padding(20).frame(width:650,height:min(610,max(360,(NSScreen.main?.visibleFrame.height ?? 800)-140)))
    }
    private var header:some View {
        ZStack {
            MenuDragArea()
            HStack(spacing:13) {
                Text("Pizza").font(.system(size:15,weight:.bold)).padding(.leading,73).allowsHitTesting(false)
                Spacer()
                Button(action:showCompact) {
                    HStack(spacing:4) {
                        Image(systemName:"arrow.down.right.and.arrow.up.left").font(.system(size:13,weight:.medium))
                        Text(tr("작은 창")).font(.system(size:12,weight:.medium))
                    }.frame(height:28).contentShape(Rectangle())
                }.accessibilityLabel(tr("작은 창으로 돌아가기")).help(tr("메뉴바의 작은 창으로 돌아가기"))
                Button { m.refreshDesk() } label:{ Image(systemName:"arrow.clockwise").frame(width:24,height:28) }
                    .disabled(m.busy).help(tr("새로고침")).keyboardShortcut("r")
                Menu {
                    Button(tr("한도 관리 및 복구")){page = .status}
                    Button(tr("배터리 진단")){m.diagnosticOpen=true}
                    Button(tr("macOS 배터리 설정 열기")){m.openBatterySettings()}
                    Divider()
                    Button(tr("Pizza 종료")){NSApp.terminate(nil)}.disabled(m.busy || m.controlBusy)
                } label:{ Image(systemName:"ellipsis.circle").frame(width:24,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("더 보기"))
            }.buttonStyle(.plain).font(.system(size:15))
            PizzaSegments(title:tr("보기"),values:[5,2,7],selected:$m.tab,height:30) {
                $0==5 ? tr("상세 보기"):$0==2 ? tr("기록"):tr("설정")
            }.frame(width:266)
        }.frame(height:53)
    }
    private var footer:some View {
        HStack(spacing:9) {
            if m.tab == 7 { BuildVersionLabel() }
            else if m.tab == 2 && !m.historyMessage.isEmpty { Text(m.historyMessage).lineLimit(1).help(m.historyMessage) }
            else if let issue=m.activeIssue {
                Button {page = .status} label:{Label(issue.summary,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)}
                    .lineLimit(1).help(issue.detail).accessibilityLabel(issue.detail)
            } else if m.applyingLimit != nil {
                Button { page = .status } label: { LimitProgressView(m:m) }
            } else if !m.displayedControlNote.isEmpty {
                let note = m.displayedControlMessage
                Button(note.summary){page = .status}.lineLimit(1).help(note.detail).accessibilityLabel(note.detail)
            } else {
                Circle().fill(m.live.sample==nil ? Color.secondary:Color.green).frame(width:6,height:6)
                Text(m.live.sample?.registryUpdatedAt.map{tr("\($0.pizzaFormatted(date:.omitted,time:.standard)) 업데이트")} ?? tr("센서 대기"))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength:5)
            Button { m.openBatterySettings() } label:{
                HStack(spacing:5) {
                    Text(m.tab==7 ? tr("macOS 배터리 설정 열기"):tr("macOS 배터리 설정"))
                    if m.tab != 7 { Image(systemName:"arrow.up.right") }
                }.foregroundStyle(.blue)
            }
            if m.tab != 7 {
                Button(tr("종료")){ NSApp.terminate(nil) }.padding(.leading,13).disabled(m.busy || m.controlBusy)
            }
        }.buttonStyle(.plain).font(.callout).frame(height:m.tab == 7 ? 34:41).padding(.horizontal,6)
    }
    var body:some View {
        VStack(spacing:0) {
            header
            Divider()
            switch m.tab {
            case 5:
                Overview(m:m,page:$page).padding(.vertical,14)
            case 2:
                HistoryView(m:m).padding(.top,15).padding(.bottom,9)
            default:
                ScrollView {
                    Preferences(m:m,page:$page).padding(.top,13).padding(.bottom,3)
                }
            }
            if m.tab == 5 { Divider() }
            if m.tab != 2 || !m.historyMessage.isEmpty { footer }
        }.padding(.horizontal,16)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .background {
            ZStack {
                Rectangle().fill(.regularMaterial)
                LinearGradient(colors:scheme == .dark ?
                    [Color(red:0.115,green:0.13,blue:0.17).opacity(0.82),Color(red:0.16,green:0.18,blue:0.22).opacity(0.68)] :
                    [Color(red:0.95,green:0.96,blue:0.985).opacity(0.78),Color(red:0.87,green:0.9,blue:0.95).opacity(0.58)],
                    startPoint:.topLeading,endPoint:.bottomTrailing)
            }
        }.ignoresSafeArea()
        .onAppear { m.refresh() }
        .sheet(isPresented:$m.diagnosticOpen){ diagnosticSheet }
        .sheet(item:$page){ current in
            InfoSheet(m:m,page:current).alert(item:$m.warning,content:prompt)
        }
        .alert(item:Binding(get:{page==nil ? m.warning:nil},set:{if page==nil {m.warning=$0}}),content:prompt)
    }
    func prompt(_ type:Model.Prompt) -> Alert {
        let title:String, body:String, action:String
        switch type {
        #if !PIZZA_NATIVE
        case .connect:
            title = tr("전용 단축어에 연결할까요?")
            let prefix = m.catalog?.shortcutPrefix ?? "Pizza Limit "
            let targets = (m.catalog?.available ?? []).map { "\(prefix)\($0)" }.joined(separator:", ")
            body = tr("\(prefix)Get은 한도 조회만 수행해야 합니다. 설정용 단축어도 확인하세요.\n\(targets)")
            action = tr("연결 및 조회")
        #endif
        case .apply:
            title = tr("수동 충전 한도를 \(m.limit)%로 설정할까요?")
            body = tr("정상 종료 시 이번 실행에서 변경한 한도를 복원합니다. 잔량보다 낮은 한도를 적용하면 macOS가 배터리를 소모할 수 있습니다.")
            action = tr("설정")
        case .beginFull:
            title = tr("이번에만 100%까지 충전할까요?")
            body = tr("완충, 외부 전원 분리, \(m.topHours)시간 경과 또는 심한 발열 중 먼저 감지한 조건에 따라 \(m.reading?.systemLimit ?? 0)%로 돌아갑니다. 복귀 시 macOS가 잔량을 낮출 수 있습니다. 잠자기 중에는 복귀가 지연될 수 있습니다. 강제 종료 후 복귀가 확인되지 않으면 직접 확인하세요.")
            action = tr("1회 완충 시작")
        case .endFull:
            title = tr("1회 완충을 종료할까요?")
            body = tr("현재 설정이 Pizza가 적용한 값과 같을 때만 직전 한도로 돌아갑니다.")
            action = tr("완충 종료")
        case .restore:
            title = tr("이전 한도를 복원할까요?")
            body = tr("현재 값이 Pizza가 마지막으로 설정한 값과 같을 때만 최초 한도로 복원합니다.")
            action = tr("복원")
        case .low, .descent:
            title = tr("\(m.selectedUpper)% 한도 시험을 준비할까요?")
            let down = type == .descent ? tr("어댑터가 연결된 상태에서도 방전될 수 있습니다. ") : ""
            body = down + tr("터미널에서 관리자 인증과 목표 확인을 마쳐야 시작합니다. 최대 4시간이며 종료 시 80% 복원을 시도합니다. 잠자기나 강제 종료 시 직접 복구가 필요할 수 있습니다.")
            action = tr("터미널에서 확인")
        case .observe50:
            title = tr("50% 장기 관측을 시작할까요?")
            body = tr("50%를 한 번 설정합니다. 잔량이 더 높으면 방전될 수 있습니다. 잠자기를 유지하며 충전 변화를 기록합니다. 80%로 돌아가려면 시험 종료를 선택하세요.")
            action = tr("터미널에서 확인")
        case .verify75:
            title = tr("75% 등록 후 바로 80%로 복원할까요?")
            body = tr("한 번만 요청합니다. 등록 확인, 전류 변화 또는 60초 경과 시 80% 복원을 시도합니다. 전원 연결 중에도 방전될 수 있습니다. 터미널에서 결과를 확인할 때까지 앱과 터미널을 열어 두세요. 복원 실패 시 직접 복구해야 할 수 있습니다.")
            action = tr("75% 점검 열기")
        case .sessionCheck:
            title = tr("관리자 설정을 읽어 볼까요?")
            body = tr("터미널에서 이번 한 번만 관리자 인증을 받습니다. 현재 저장값과 등록 상태를 읽고 종료하며 충전 설정을 바꾸지 않습니다.")
            action = tr("읽기 점검 열기")
        case .recoverSession:
            if case let .record(r) = m.sessionJournal, r.phase == .external {
                title = tr("기존 80% 한도와 등록을 확인할까요?")
                body = tr("한도를 변경하지 않습니다. 터미널에서 본인 확인 후 두 값이 모두 80%인 경우에만 중단된 시험 기록을 정리합니다.")
                action = tr("기록 확인 열기")
            } else {
                title = tr("이전 시험의 80% 복원을 확인할까요?")
                body = tr("터미널에서 본인 확인 후 복구 기록이 가리키는 한도만 복원합니다. 외부 변경이나 일시 완충이 감지되면 적용을 보류합니다.")
                action = tr("복구 열기")
            }
        case .stopTrial:
            title = tr("관측을 초기화할까요?")
            body = tr("저장하지 않은 관측 데이터가 사라집니다. 설정한 충전 한도는 그대로 유지됩니다.")
            action = tr("초기화")
        case .release:
            title = tr("복구 기록을 해제할까요?")
            body = tr("한도는 유지됩니다. 이 기록으로 자동 복원할 수 없게 됩니다.")
            action = tr("기록 해제")
        case .erase:
            title = tr("배터리 기록을 삭제할까요?")
            body = tr("이 Mac의 상세 기록과 일별 요약을 삭제하고 배터리 기록을 끕니다. 진단 로그는 계속 저장되며 기존 로그와 복구 기록, 내보낸 파일은 유지됩니다.")
            action = tr("기록 삭제")
        }
        let onConfirm = { m.perform(type) }
        let button: Alert.Button = type == .observe50 || type == .verify75 || type == .descent || type == .erase || type == .release || type == .stopTrial ?
            .destructive(Text(action),action:onConfirm) : .default(Text(action),action:onConfirm)
        return Alert(title:Text(title),message:Text(body),primaryButton:button,secondaryButton:.cancel(Text(tr("취소"))))
    }
}
