// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

private extension View {
    // Keep the Shortcuts build compatible with macOS 13.
    @ViewBuilder func pizzaOnChange<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

struct Preferences:View {
    @ObservedObject var m:Model
    @Binding var page:InfoPage?
    @AppStorage(PizzaLanguage.preferenceKey) private var language = PizzaLanguage.system
    @AppStorage("pizzaAppearance") private var appearance=0
    @AppStorage("pizzaDarkPopover") private var darkPopover=false
    private func row<Accessory:View>(_ symbol:String,_ title:String,@ViewBuilder accessory:()->Accessory)->some View {
        HStack(spacing:13) {
            Image(systemName:symbol).frame(width:18).font(.system(size:14)).foregroundStyle(.secondary)
            Text(title).fontWeight(.medium)
            Spacer(minLength:3)
            accessory()
        }.frame(height:39).padding(.horizontal,16).contentShape(Rectangle())
    }
    private var line:some View { Divider().padding(.leading,44).padding(.trailing,16) }
    private func link(_ symbol:String,_ title:String,_ detail:String,run:@escaping ()->Void)->some View {
        Button(action:run) {
            row(symbol,title) {
                Text(detail).foregroundStyle(.secondary)
                Image(systemName:"chevron.right").foregroundStyle(.secondary).font(.caption.bold())
            }
        }.buttonStyle(.plain)
    }
    private func section<Content:View>(_ title:String,@ViewBuilder rows:()->Content)->some View {
        VStack(alignment:.leading,spacing:9) {
            Text(title).font(.headline).padding(.leading,7)
            VStack(spacing:0) { rows() }.pizzaSurface()
        }
    }
    var body:some View {
        VStack(spacing:13) {
            section(tr("일반")) {
                row("globe",tr("언어")) {
                    Picker(tr("언어"),selection:$language) {
                        Text(tr("시스템 설정 따르기")).tag(PizzaLanguage.system)
                        Text(verbatim:"English").tag(PizzaLanguage.english)
                        Text(verbatim:"한국어").tag(PizzaLanguage.korean)
                    }.labelsHidden().pickerStyle(.menu).fixedSize()
                }
                if language != PizzaLanguage.atLaunch {
                    Text(tr("다음 실행부터 적용됩니다. 한도 관리 중에는 현재 앱을 계속 사용하세요."))
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal,16).padding(.bottom,8)
                }
                line
                row("circle.lefthalf.filled",tr("화면 모드")) {
                    PizzaSegments(title:tr("화면 모드"),values:[0,1,2],selected:$appearance) {
                        $0==0 ? tr("시스템"):$0==1 ? tr("라이트"):tr("다크")
                    }.frame(width:218)
                        .pizzaOnChange(of:appearance){ value in AppDelegate.applyTheme(value) }
                }
                line
                row("moon",tr("메뉴 막대 팝업만 다크 모드로 표시")) {
                    Toggle(tr("팝업 다크 모드"),isOn:$darkPopover).labelsHidden().toggleStyle(.switch)
                }.disabled(appearance != 0).help(tr("시스템 화면 모드에서 사용할 수 있습니다."))
                #if PIZZA_NATIVE
                line
                LoginSetting(m:m).frame(height:39).padding(.horizontal,16)
                #endif
            }
            section(tr("배터리")) {
                row("bell",tr("배터리 부족 알림")) {
                    Picker(tr("알림"),selection:$m.notifyLevel) {
                        Text(tr("끔")).tag(0)
                        ForEach(Array(stride(from:20,through:90,by:5)),id:\.self){ Text("\($0)%").tag($0) }
                    }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize()
                    .pizzaOnChange(of:m.notifyLevel){ _ in m.checkThreshold() }
                }.help(tr("전원 분리 시 선택한 배터리 잔량에서 알립니다."))
                line
                row("bolt.fill",tr("1회 완충 최대 시간")) {
                    Picker(tr("최대 시간"),selection:$m.topHours) {
                        ForEach(1...3,id:\.self){ Text(tr("\($0)시간")).tag($0) }
                    }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize().disabled(m.reading?.topUpExpiresAt != nil)
                }
                #if PIZZA_NATIVE
                line
                link("arrow.triangle.2.circlepath",tr("50% 자동 재적용"),m.autoInstalled ? tr("이전 도우미 확인"):tr("끔")){ page = .auto }
                #endif
            }
            section(tr("관리 및 진단")) {
                #if PIZZA_NATIVE
                link("lock.shield",tr("충전 도우미"),m.controlInstalled ? tr("설치됨"):m.previousControl ? tr("업데이트 필요"):tr("설치 안 됨")){ page = .helper }
                line
                #endif
                link("slider.horizontal.3",tr("한도 관리 및 복구"),m.ownerText){ page = .status }
                line
                link("waveform.path.ecg",tr("배터리 진단"),tr("점검 기록 보기")){ m.diagnosticOpen=true }
            }
        }
    }
}

struct InfoSheet:View {
    @ObservedObject var m:Model
    let page:InfoPage
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder private var recovery:some View {
        LimitCheckView(m:m)
        #if PIZZA_NATIVE
        Text(Model.lowLimitRequirement)
        Text(tr("관리자 도우미가 필요합니다. 슬라이더를 놓으면 적용을 요청하고 어댑터를 연결한 상태에서도 방전될 수 있습니다. 80%로 복원한 뒤 더 높은 한도나 1회 완충을 선택하세요."))
        #else
        Text(tr("단축어 비교용 빌드입니다. 50~75% 상시 관리에는 지원 환경에서 네이티브 앱과 같은 빌드의 관리자 도우미가 필요합니다."))
        #endif
        Text(tr("다른 전원 정책이나 센서 이상이 감지되면 변경을 보류합니다. 충전 이상이 지속되면 조건을 확인한 뒤 80% 복원을 시도합니다."))
        #if PIZZA_NATIVE
        if m.sessionBusy || !m.sessionMessage.isEmpty { SessionCard(m:m) }
        if let issue=m.protectionIssue { Text(issue).foregroundStyle(.orange) }
        #else
        if !m.connected, m.catalog != nil { Button(tr("연결…")){m.warning = .connect} }
        #endif
        if !m.displayedControlNote.isEmpty { Text(m.displayedControlNote).foregroundStyle(.secondary) }
        Text(m.message).foregroundStyle(m.problem ? Color.orange:Color.secondary).textSelection(.enabled)
        if let time=m.reading?.topUpExpiresAt {
            HStack {
                Text(tr("완충 종료 예정  ")+time.pizzaFormatted(date:.omitted,time:.shortened))
                Spacer()
                Button(tr("완충 종료…")){m.warning = .endFull}.disabled(!m.connected || m.waiting || m.runningConflict != nil || m.busy)
            }
        }
        HStack {
            if !m.connected { Button(tr("한도 다시 확인")){m.discover()} }
            if m.reading?.restoreLimit != nil && m.reading?.topUpExpiresAt == nil {
                Button(tr("기존 한도 복원…")){m.warning = .restore}.disabled(!m.connected || m.waiting || m.runningConflict != nil)
            }
            if m.needsAttention { Button(tr("복구 기록 해제…")){m.warning = .release} }
            if m.trial.started && !m.sessionBusy { Button(tr("이전 관측 종료…")){ m.warning = .stopTrial } }
            #if PIZZA_NATIVE
            if m.plan.experimental && !m.sessionBusy && !m.armedLimit {
                Button(m.controlInstalled ? tr("\(m.selectedUpper)% 적용"):tr("도우미 설정…")) { m.commitLimit() }.disabled(m.rangeLocked)
            }
            #endif
        }.disabled(m.busy || m.controlBusy)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(page == .guide ? tr("충전 한도"):PizzaLanguage.current.label(page.rawValue)).font(.title3.bold())
                Spacer()
                Button(tr("닫기")){dismiss()}.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    switch page {
                    case .guide: ChargeGuideView(m:m)
                    case .run: DeskView(m:m)
                    case .status: recovery
                    case .helper:
                        #if PIZZA_NATIVE
                        ControlPanel(m:m)
                        Auto50Panel(m:m)
                        #endif
                    case .auto:
                        Text(tr("macOS나 다른 앱이 한도를 80%로 바꾼 경우 Pizza가 자동으로 다시 낮추지 않습니다. 기존 관리 세션에서 조건이 충족되면 ‘한도 확인’에서 직접 다시 적용할 수 있습니다."))
                        #if PIZZA_NATIVE
                        Auto50Panel(m:m)
                        if m.resumeOffer != nil { SessionCard(m:m) }
                        #endif
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6).textSelection(.enabled)
            }
        }.padding(20).frame(width:page == .guide ? 495:590,height:page == .helper || page == .auto ? 315:455)
    }
}
