// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import Security
import PizzaCore

extension Model {
    var managedTrial:SessionCommand {
        .trial(selectedUpper,descent:(sample?.percent ?? 0)>selectedUpper)
    }
    var managedBlock:String? {
        if case .trial(_,true)=managedTrial { return descentReason }
        return lowReason
    }
    func inspectSensors() {
        guard !checkingSession, !sessionBusy, !busy, plan.experimental else { return }
        checkingSession=true
        previewCheck=nil
        sessionMessage=""
        let target=selectedUpper, command=managedTrial
        Task {
            defer { checkingSession=false }
            let registration=await Task.detached(priority:.userInitiated) { PowerRegistration.read() }.value
            let sample=Reader.singleBattery()
            let now=Date()
            let x=SessionInput(time:now,uptime:ProcessInfo.processInfo.systemUptime,sample:sample,
                               registration:registration,full:FullRequest.read(),
                               normal:ProcessInfo.processInfo.thermalState == .nominal && heat.state == .normal,
                               available:SessionInput.supported && connected && !problem && !trendConflict &&
                                 Guard.conflict == nil && !needsAttention && SessionJournal.inspect() == .absent,
                               value:reading?.systemLimit)
            guard case let .trial(n,down) = command, n==target, target==selectedUpper else { return }
            previewCheck=SessionPreview(target:n,descent:down,input:x)
            refreshDesk()
        }
    }

    func launchManaged(_ command:SessionCommand) {
        #if PIZZA_NATIVE
        guard SessionInput.supported, !busy, sessionCommand==nil else { return }
        let current=SessionJournal.inspect()
        switch command {
        case .check: break
        case .recover:
            guard case .record=current, current==sessionJournal, Guard.conflict==nil, !needsAttention else {
                sessionMessage=tr("기록 또는 다른 제어 상태를 확인하세요."); return
            }
        case .observe50:
            guard selectedUpper==50 else { return }
            commitLimit()
            return
        case .verify75:
            guard current == .absent, !needsAttention, managedBlock == nil,
                  managedTrial == .trial(75,descent:true), sample?.percent == 80,
                  sample?.milliamps == 0, sample?.charging == false,
                  Guard.conflict==nil, previewCheck?.valid(for:managedTrial,now:Date())==true else {
                sessionMessage=tr("잔량 80%와 배터리 전류 0 mA에서 센서를 다시 확인하세요."); return
            }
        case .trial:
            guard current == .absent, !needsAttention, managedBlock==nil, managedTrial==command,
                  Guard.conflict==nil, previewCheck?.valid(for:command,now:Date())==true else {
                sessionMessage=tr("점검 후 조건이 달라졌습니다. 센서를 다시 확인하세요."); return
            }
        }
        if command == .recover, case .record(let r)=current, LimitCatalog.trialLevels.contains(r.target), controlInstalled {
            sendControl(.restore); return
        }
        guard openSessionLauncher(command.resource) else { return }
        if command.target != nil {
            sessionCommand=command
            commandExpiry=Date().addingTimeInterval(180)
            observedReceipt=nil
            previewCheck=nil
            sessionTimer?.invalidate()
            let timer=Timer(timeInterval:command == .verify75 ? 0.75 : 3,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.pollManagedSession() }
            }
            RunLoop.main.add(timer,forMode:.common)
            sessionTimer=timer
        }
        switch command {
        case .check: sessionMessage=tr("조회 결과는 터미널에 표시됩니다. 충전 한도는 바뀌지 않습니다.")
        case .recover: sessionMessage=tr("터미널에서 복구 결과를 확인하고 다시 확인을 누르세요.")
        case .observe50, .verify75, .trial: sessionMessage=tr("터미널에서 관리자 인증 후 ")+command.confirmation+tr(" 입력 · 취소는 Return")
        }
        #endif
    }

    @discardableResult func openSessionLauncher(_ resource:String) -> Bool {
        guard let url=Bundle.main.url(forResource:resource,withExtension:"command",subdirectory:"Session"),
              FileManager.default.isExecutableFile(atPath:url.path) else {
            sessionMessage=tr("시험용 보조 프로그램을 찾을 수 없습니다."); return false
        }
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code)==errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue:kSecCSCheckNestedCode),nil)==errSecSuccess else {
            sessionMessage=tr("앱 서명을 확인하지 못했습니다. 관리자 프로그램을 실행하지 않았습니다.")
            return false
        }
        let terminal=URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url],withApplicationAt:terminal,configuration:NSWorkspace.OpenConfiguration()) { [weak self] _,error in
            if error != nil {
                Task { @MainActor in
                    self?.interruptManagedSession()
                    self?.sessionMessage=tr("터미널을 열 수 없습니다. 한도를 변경하지 않았습니다.")
                }
            }
        }
        return true
    }

    func interruptManagedSession() {
        previewCheck=nil
        if SessionInterruption.decide(command: sessionCommand, journal: sessionJournal) == .interrupt {
            SessionCommand.cancel()
            sessionMessage=tr("중단 신호 전송 · 80% 설정과 전원 등록을 확인하세요.")
        }
        clearSessionCommand()
    }

    func clearSessionCommand() {
        sessionCommand=nil
        sessionTimer?.invalidate()
        sessionTimer=nil
        commandExpiry=nil
        observedReceipt=nil
    }

    // The helper independently validates all input. The GUI never sends a
    // start command via notifications, only a liveness hint and stop signal.
    func pollManagedSession() {
        let record=SessionJournal.inspect()
        if sessionJournal != record {
            sessionJournal=record
            switch record {
            case .invalid: limitNotice = nil
            case .absent:
                if let target=limitNotice?.target, target < 80 { limitNotice = nil }
            case .record(let r):
                if r.phase == .external || (r.phase == .restoring && limitNotice?.target != 80) { limitNotice = nil }
            }
            invalidateSessionReadings()
            if case let .record(r)=record, r.phase == .restoring || r.phase == .external {
                if trial.started { trial.interrupt() }
                watching=false
            }
            if !busy && connected && warning == nil { perform(nil) }
        }
        guard let command=sessionCommand else { return }
        switch record {
        case .invalid:
            interruptManagedSession()
            sessionMessage=tr("복구 기록을 확인할 수 없어 시험을 중단합니다.")
            return
        case .absent:
            if observedReceipt != nil {
                interruptManagedSession()
                sessionMessage=tr("시험 기록 종료 · 다시 확인을 눌러 80% 복원 여부를 확인하세요.")
                observedReceipt=nil
                return
            }
            if commandExpiry.map({ $0 < Date() }) != false {
                interruptManagedSession()
                sessionMessage=tr("인증 대기 종료 · 다시 점검한 뒤 시작하세요.")
                return
            }
        case let .record(r):
            guard r.target == command.target, observedReceipt == nil || observedReceipt == r.id else {
                interruptManagedSession(); return
            }
            observedReceipt=r.id
            if r.phase == .observing {
                clearSessionCommand()
                sessionMessage=""
                return
            }
            if r.phase == .external {
                interruptManagedSession()
                sessionMessage=tr("다른 설정이 감지되어 시험을 종료했습니다. 외부 한도를 덮어쓰지 않습니다.")
                return
            }
            if r.phase == .restoring {
                sessionMessage = tr("80% 복원 상태는 터미널에서 확인하세요.")
            } else if r.phase == .active {
                if command == .verify75 {
                    sessionMessage = tr("75% 등록 점검 중 · 등록 확인 즉시 80% 복원 시도")
                } else {
                    sessionMessage = live.trialObservation(target:r.target,
                        saved:connected && !waiting && !problem ? reading?.systemLimit : nil,
                        registration:registration, full:fullRequest)
                    if !trial.started && !watching && registration == .limit(r.target) { beginWatch() }
                }
            }
            if Date().timeIntervalSince(r.started) > 15100 {
                interruptManagedSession(); return
            }
        }
        if Guard.conflict != nil || needsAttention || !command.pulse() {
            interruptManagedSession()
        }
    }
}

#if PIZZA_NATIVE
struct SessionCard: View {
    @ObservedObject var m:Model
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Label(tr("충전 한도 복구"),systemImage:"shield.lefthalf.filled").font(.headline)
            if m.sessionBusy {
                switch m.sessionJournal {
                case .invalid: Text(tr("복구 기록을 읽지 못했습니다. 시스템 설정에서 충전 한도를 확인하세요."))
                case .absent: Text(tr("선택 \(m.selectedUpper)% · 관리자 승인 대기"))
                case let .record(r):
                    Text(tr("목표 \(r.target)%   ·   복원 기준 80%   ·   ")+r.started.pizzaFormatted(date:.omitted,time:.shortened))
                    if r.phase == .external {
                        Text(tr("외부 변경을 감지해 복원을 멈췄습니다. 시스템 설정에서 한도를 확인하세요. 저장값과 등록값이 모두 80%이면 기록을 정리할 수 있습니다.")).foregroundStyle(.orange)
                    } else if r.phase == .observing {
                        if m.guardedSession==r.id {
                            Text(tr("종료 감시 중 · Pizza 종료 시 80% 복원 시도"))
                            if m.resumeOffer==r.id {
                                Text(tr("macOS에서 80%가 확인됐습니다. 직접 선택하기 전까지 유지합니다."))
                                Button(tr("\(r.target)% 다시 적용")){ m.confirmResume() }
                            }
                        } else {
                            Text(tr("종료 감시 미확인 · 80% 복원 상태를 확인하세요.")).foregroundStyle(.orange)
                        }
                        ForEach(ObservationWarning.allCases.filter { m.observationWarnings.contains($0) }, id: \.rawValue) { issue in
                            Label(issue.title, systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if m.longObservationLowBattery {
                            Label(tr("잔량 30% 이하 · 충전 미확인. 자동 관리를 종료하고 80% 한도를 복원하세요."), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    } else if m.sessionCommand == nil && m.applyingLimit == nil {
                        Text(tr("이전 변경 기록이 남아 있습니다. 실제 한도를 확인하세요.")).foregroundStyle(.orange)
                    }
                }
                if m.sessionCommand != nil {
                    Button(m.sessionJournal == .absent ? tr("인증 대기 중단") : tr("중단 및 80% 복원 요청")){ m.interruptManagedSession() }
                } else if case let .record(r) = m.sessionJournal {
                    Button(r.phase == .external ? tr("80% 확인 및 기록 정리…") : r.phase == .observing ? tr("자동 관리 종료 및 80% 복원…") : tr("80% 복원…")) { m.warning = .recoverSession }
                }
            }
            if !m.sessionMessage.isEmpty { Text(m.sessionMessage).fontWeight(.medium) }
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
            .padding(12).background(.teal.opacity(0.065),in:RoundedRectangle(cornerRadius:12))
    }
}
#endif
