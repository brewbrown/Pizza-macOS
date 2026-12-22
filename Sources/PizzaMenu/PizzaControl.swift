// SPDX-License-Identifier: MPL-2.0
#if PIZZA_NATIVE
import SwiftUI
import ServiceManagement
import Security
import PizzaCore

private let controlPath="/Library/LaunchDaemons/local.pizza.control.plist"
let clientHash:String? = {
    var code:SecCode?
    var binary:SecStaticCode?
    var info:CFDictionary?
    guard SecCodeCopySelf([], &code)==errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &binary)==errSecSuccess, let binary,
          SecCodeCopySigningInformation(binary, [], &info)==errSecSuccess,
          let hash=(info as? [String:Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
    return hash.map { String(format:"%02x",$0) }.joined()
}()

extension Model {
    var previousControl:Bool { FileManager.default.fileExists(atPath:controlPath) }
    var controlInstalled:Bool {
        guard let clientHash else { return false }
        return InstalledControl.active == clientHash
    }
    func openControlPackage(_ name:String) {
        guard !busy, reading?.topUpExpiresAt == nil, !needsAttention, SessionJournal.inspect() == .absent else {
            controlNote=tr("1회 완충과 한도 관리를 종료하고 복원 결과를 확인한 뒤 진행하세요.")
            return
        }
        let file=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(name+".pkg")
        if !FileManager.default.fileExists(atPath:file.path) || !NSWorkspace.shared.open(file) {
            controlNote=tr("앱과 같은 폴더에서 ")+name+tr(".pkg 설치 파일을 확인하세요.")
        }
    }
    func enableControl() {
        guard sessionJournal == .absent, !autoInstalled else {
            controlNote=tr("기존 50% 도우미를 제거하고 80% 복원을 확인한 뒤 업데이트하세요.")
            return
        }
        if controlInstalled { sendControl(.probe); return }
        controlNote=tr("설치 프로그램에서 도우미를 승인하세요.")
        openControlPackage("PizzaControl")
    }
    var protectionIssue: String? { protectionNotice?.detail }

    var protectionNotice: PanelNotice? {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && !SessionInput.supported {
            return PanelNotice(tr("macOS 또는 펌웨어 변경 · 읽기 전용 · 시스템 설정에서 한도 확인"),
                               summary: tr("읽기 전용 · 배터리 설정에서 한도 확인"))
        }
        if autoInstalled { return PanelNotice(tr("이전 50% 도우미 제거 필요")) }
        if case .record(let record)=sessionJournal {
            if record.phase == .restoring && !(controlBusy && limitNotice?.target == 80) { return PanelNotice(tr("80% 복원 확인 필요 · 상세 보기")) }
            if record.phase == .observing && record.protection == nil { return PanelNotice(tr("이전 관측 종료 및 80% 복원 필요")) }
        }
        return protectionWarning.map { PanelNotice($0) }
    }

    func verifySupervisor() {
        guard let id=guardedSession, id==observationID, !controlBusy, !checkingGuard,
              !sleepingNow, Date().timeIntervalSince(guardCheckAt) >= [60.0,5,30][min(probeMisses,2)] else { return }
        guardCheckAt=Date()
        checkingGuard=true
        Task {
            let ok=await Task.detached { PizzaAction.probe.send(target:80)==1 }.value
            checkingGuard=false
            guard guardedSession==id, observationID==id, !controlBusy else { return }
            if ok {
                if probeMisses>0 { protectionWarning=nil }
                probeMisses=0
                return
            }
            resumeOffer=nil
            armedLimit=false
            probeMisses+=1
            protectionWarning=tr("종료 감시 연결 끊김 · 80% 복원 확인 필요")
            if probeMisses>=3 { guardedSession=nil }
        }
    }

    func confirmResume() {
        guard probeMisses==0, let id=resumeOffer, id==guardedSession, id==observationID,
              !controlBusy, !busy, !sleepingNow, !heat.blocked, runningConflict==nil,
              !trendConflict, fullRequest == .notObserved, !wakeGate.waiting,
              let row=sample, row.onAC, row.externalConnected==true,
              row.registryIsFresh(at:Date()), let target=managedTarget,
              MenuPolicy.canResume(row.percent,target:target),
              reading?.systemLimit==80, registration == .limit(80) else { return }
        resumeOffer=nil
        sendControl(.resume)
    }

    func commitLimit() {
        guard !rangeLocked, !draggingLimit else { return }
        if selectedUpper < 80, let reason=protectionNotice {
            armedLimit=false; controlMessage=reason; syncLimitSelection(discard:true); return
        }
        if let active=managedTarget {
            guard active != selectedUpper else { return }
            guard selectedUpper <= 80 else {
                syncLimitSelection(discard:true)
                controlNote=tr("80%로 복원한 뒤 더 높은 한도를 선택하세요.")
                return
            }
            guard controlInstalled else { syncLimitSelection(discard:true); enableControl(); return }
            if selectedUpper < 80 && (live.sample?.externalConnected != true || heat.blocked || trendConflict) {
                syncLimitSelection(discard:true)
                controlNote=tr("전원과 센서가 안정된 뒤 다시 선택하세요.")
                return
            }
            sendControl(.restore,then:selectedUpper < 80 ? selectedUpper : nil)
            return
        }
        guard plan.experimental, sessionJournal == .absent else { return }
        guard !needsAttention, reading?.topUpExpiresAt == nil, reading?.systemLimit == 80 else {
            controlNote=tr("기존 한도를 80%로 복원한 뒤 다시 선택하세요.")
            return
        }
        guard SessionInput.supported, catalog?.canRequestTrial == true else {
            controlMessage = SessionInput.supported
                ? PanelNotice(tr("이 Mac에서 80% 미만 설정을 확인할 수 없습니다."))
                : .unsupportedLimit(Self.lowLimitRequirement)
            return
        }
        guard controlInstalled else {
            syncLimitSelection(discard:true)
            enableControl()
            return
        }
        armedLimit=true
        controlNote=tr("\(selectedUpper)% 요청 · 전원 및 센서 확인 중")
        refreshDesk()
    }
    func checkControl() {
        guard !controlBusy, !sleepingNow, !draggingLimit, sessionCommand==nil else { return }
        let active=managedTarget != nil
        if resumeOffer != nil && (reading?.systemLimit != 80 || registration != .limit(80)) { resumeOffer=nil }
        guard protectionIssue == nil else { armedLimit=false; return }
        guard active || (armedLimit && plan.experimental && sessionJournal == .absent) else { return }
        let target=managedTarget ?? selectedUpper
        guard controlInstalled else {
            controlNote=previousControl ? tr("도우미 업데이트 필요 · 설정에서 승인하세요.") : tr("Pizza 도우미 설치 필요")
            return
        }
        guard let row=sample, row.onAC, row.externalConnected==true else {
            if armedLimit { controlNote=tr("\(target)% 예약 · 어댑터 연결 대기") }
            return
        }
        guard !waiting, !busy, connected, !problem, let reading, let registeredAt,
              (0...75).contains(Date().timeIntervalSince(registeredAt)), (0...100).contains(Date().timeIntervalSince(reading.checkedAt)),
              let action=PizzaAction.decide(armed:armedLimit,active:active,plugged:true,percent:row.percent,
                manual:reading.systemLimit,registration:registration,
                blocked:heat.blocked || needsAttention || runningConflict != nil || trendConflict ||
                    fullRequest != .notObserved || wakeGate.waiting || !row.registryIsFresh(at:Date()) ||
                    (row.milliamps ?? -1)<0 || (row.temperatureC ?? 100)>=40,target:target) else {
            if armedLimit { controlNote=tr("\(target)% 적용 대기 · 전원 및 센서 확인 중") }
            return
        }
        if action == .resume {
            // 80% may be a deliberate change in System Settings. Never guess its origin.
            guard let id=guardedSession, id==observationID, case .record(let r)=sessionJournal,
                  r.lastAutomaticAttempt.map({ Date().timeIntervalSince($0)>=3600 }) ?? true else { return }
            if resumeOffer != id { resumeOffer=id }
            return
        }
        sendControl(action)
    }
    func checkSafetyRestore() {
        guard observationWatch.recoveryDue, let target=managedTarget, let id=observationID, safetyAttempt != id,
              !controlBusy, !busy, !sleepingNow, !wakeGate.waiting, !draggingLimit,
              !needsAttention, runningConflict == nil, !trendConflict, !heat.blocked,
              confirmedLimit == target, let row=live.sample,
              observationWarnings.contains(row.charging ? .limit : .undercharge),
              controlInstalled else { return }
        let input=SessionInput(time:Date(),uptime:ProcessInfo.processInfo.systemUptime,sample:row,
            registration:registration,full:fullRequest,normal:heat.state == .normal,
            available:SessionInput.supported,value:reading?.systemLimit)
        guard input.permitsSafetyRestore(target:target) else { return }
        safetyAttempt=id
        logLongObservation("safetyRestoreRequested")
        sendControl(.safetyRestore)
    }
    func sendControl(_ action:PizzaAction, then next:Int?=nil) {
        guard !controlBusy else { return }
        guard SessionInput.supported else {
            armedLimit=false; controlMessage = .unsupportedLimit(Self.lowLimitRequirement)
            return
        }
        guard controlInstalled else { openControlPackage("PizzaControl"); return }
        let restoring=action == .restore || action == .safetyRestore
        let target:Int
        var expectedID:UUID?
        if restoring || action == .resume {
            guard case .record(let r)=sessionJournal, SessionJournal.inspect() == sessionJournal else { return }
            target=r.target
            expectedID=r.id
        } else { target=selectedUpper }
        if action != .probe { armedLimit=false }
        resumeOffer=nil
        if action == .apply || action == .resume { beginLimitNotice(target:target, supervised:true) }
        else if action == .restore { beginLimitNotice(target:80) }
        else if action == .safetyRestore { limitNotice = nil }
        controlBusy=true
        controlNote = restoring ? tr("80% 복원 중") : action == .probe ? tr("도우미 연결 확인 중") : tr("\(target)% 적용 확인 중")
        let session=expectedID
        Task {
            let result=await Task.detached(priority:.userInitiated) { action.send(target:target,session:session) }.value
            pollManagedSession()
            if action == .safetyRestore { logLongObservation(result==1 ? "safetyRestored80" : "safetyRestoreUnconfirmed") }
            if result==1 {
                protectionWarning=nil
                if restoring { guardedSession=nil }
                if action == .apply || action == .resume {
                    probeMisses=0
                    guardedSession=observationID
                    guardCheckAt=Date()
                }
                if restoring {
                    if let next, selectedUpper==next, sessionJournal == .absent {
                        armedLimit=true
                        controlNote=tr("\(next)% 변경 준비 중")
                    } else {
                        setRestoredPlan()
                        controlNote=action == .safetyRestore ? tr("충전 이상 감지 · 80% 자동 복원 완료") : tr("80% 복원 확인")
                    }
                } else {
                    controlNote=action == .probe ? tr("도우미 연결 확인") : ""
                }
            } else {
                if action != .probe { limitNotice = nil }
                armedLimit=false
                controlNote = result==0 ? tr("도우미 연결 또는 요청 실패 · 설정에서 연결을 확인하세요.") : tr("적용 미확인 · 전원, 온도와 등록값을 확인하세요.")
                if result==3 { controlNote=tr("미지원 macOS 또는 전원 관리 인터페이스 · 한도 변경 보류") }
                if result==5 { controlNote=tr("종료 감시 또는 복구 조건을 확인할 수 없습니다. 한도를 확인하세요.") }
                if result==5 || result==3 { protectionWarning=controlNote }
                let alert=NSAlert()
                alert.messageText=restoring ? tr("Pizza · 80% 복원 확인 필요") : tr("Pizza · 충전 한도 확인 필요")
                alert.informativeText=controlNote
                alert.runModal()
            }
            controlBusy=false
            if result != 1 && managedTarget != nil { syncLimitSelection(discard:true) }
            refreshDesk()
        }
    }

}

struct LoginSetting:View {
    @ObservedObject var m:Model
    var body:some View {
        HStack {
            Label(tr("로그인 시 Pizza 열기"),systemImage:"power")
            Spacer()
            Toggle(tr("로그인 시 Pizza 열기"),isOn:Binding(get:{ SMAppService.mainApp.status == .enabled },set:{ on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    m.objectWillChange.send()
                } catch { m.controlNote=error.localizedDescription }
            })).labelsHidden().toggleStyle(.switch)
        }
    }
}

struct ControlPanel:View {
    @ObservedObject var m:Model
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label(m.controlInstalled ? tr("설치됨") : m.previousControl ? tr("업데이트 필요") : tr("설치 안 됨"),systemImage:m.controlInstalled ? "checkmark.circle.fill" : "puzzlepiece.extension")
                Spacer()
                if m.controlInstalled {
                    Button(tr("연결 확인")){ m.sendControl(.probe) }
                    Button(tr("제거…")){ m.openControlPackage("RemovePizzaControl") }.disabled(m.sessionBusy || m.armedLimit)
                } else {
                    Button(m.previousControl ? tr("도우미 업데이트…") : tr("도우미 설치…")){ m.enableControl() }
                }
            }.disabled(m.controlBusy)
            if m.observationID != nil {
                HStack {
                    Button(tr("한도 유지하고 업데이트…")) { m.selectUpdate() }.disabled(!m.canTransfer)
                    Text(tr("새 버전의 PizzaUpdate.pkg 승인 후 앱 선택")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let issue=m.protectionIssue { Text(issue).foregroundStyle(.orange) }
            Text(tr("50~75% 관리 중 Pizza가 종료되면 도우미가 80% 복원을 시도합니다. 외부에서 80%로 바뀌면 확인 전까지 유지합니다."))
                .font(.callout).foregroundStyle(.secondary)
            if !m.controlNote.isEmpty { Text(m.controlNote).font(.callout) }
        }.padding(18).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
    }
}
#endif
