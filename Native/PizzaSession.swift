// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import PizzaCore

private func snapshot(_ available:Bool, privileged:Bool) -> SessionInput {
    let reg = PowerRegistration.read()
    let limit = privileged ? Int(PizzaSessionGet()) : -1
    let row = Reader.singleBattery()
    let system = ProcessInfo.processInfo
    return .init(time:Date(),uptime:system.systemUptime,sample:row,registration:reg,full:FullRequest.read(),
                 normal:system.thermalState == .nominal,available:available,value:limit > 0 ? limit : nil)
}

final class MacSession: SessionPort {
    let store:SessionJournal
    var control:Int32 = -1
    var orphan=false
    var active:Bool { orphan || (control >= 0 ? PizzaControlAlive(control)==1 : pulse?.alive == true) }
    let pulse:SessionPulse?
    init(_ store:SessionJournal,_ pulse:SessionPulse?) { self.store=store; self.pulse=pulse }
    func load()->JournalView { store.load() }
    func replace(_ expected:SessionReceipt?,with next:SessionReceipt?) throws {
        try store.replace(expected,with:next)
    }
    func read()->SessionInput { snapshot(PizzaSessionStopped() == 0 && active,privileged:true) }
    func remindRegistration(_ receipt: SessionReceipt) {
        guard !orphan, control >= 0, active, receipt.phase == .active,
              receipt.lastAutomaticAttempt == nil, let scope = receipt.protection,
              SessionInput.supported, scope.sameBoot(ChargePlatform.boot),
              scope.permits(build:ChargePlatform.build,firmware:ChargePlatform.firmware,user:PizzaConsoleUser()),
              PizzaPowerInterface() == 1, PizzaOtherController() == 0,
              FullRequest.read() == .notObserved, ProcessInfo.processInfo.thermalState == .nominal,
              load() == .record(receipt), PizzaControlOwner(control) == 1, active else { return }
        PizzaSessionRemind(Int32(receipt.target))
    }
    func change(_ expected:Int,to next:Int)->Int {
        guard SessionInput.supported, PizzaPowerInterface()==1, case .record(let r)=load(),
              FullRequest.read() == .notObserved else { return 0 }
        if let scope=r.protection {
            guard scope.permits(build:ChargePlatform.build,firmware:ChargePlatform.firmware,user:PizzaConsoleUser()),
                  PizzaOtherController()==0 else { return 0 }
            if next < 80 {
                guard !orphan, control >= 0, PizzaControlOwner(control)==1,
                      scope.sameBoot(ChargePlatform.boot) else { return 0 }
            }
        }
        if orphan {
            guard r.protection != nil, r.recoveryIssued==true, next==80,
                  ProcessInfo.processInfo.thermalState == .nominal, PizzaSessionStopped()==0 else { return 0 }
        }
        if next < 80 {
            guard expected == 80, r.phase == .pending, r.target == next, active,
                  ProcessInfo.processInfo.thermalState == .nominal, PizzaSessionStopped() == 0 else { return 0 }
        } else {
            guard next == 80, r.phase == .restoring, r.target == expected else { return 0 }
        }
        return Int(PizzaSessionChange(Int32(expected),Int32(next)))
    }
}

@main struct PizzaSession {
    static func show(_ x:SessionInput) {
        let value=x.value.map { "\($0)%" } ?? tr("미확인")
        let level=x.sample.map { "\($0.percent)%" } ?? tr("미확인")
        let temp=x.sample?.temperatureC.map { String(format:"%.1f°C",$0) } ?? tr("미확인")
        let current=x.sample?.milliamps.map { "\($0) mA" } ?? tr("미확인")
        print(tr("저장 \(value) · 등록 \(x.registration) · 잔량 \(level) · 전류 \(current) · 온도 \(temp) · 일시 완충 \(x.full.label)"))
    }

    // Never leave an authenticated helper waiting for input indefinitely.
    static func confirmed(_ command:SessionCommand) -> Bool {
        let deadline = ContinuousClock.now.advanced(by:.seconds(120))
        var line = [UInt8]()
        while ContinuousClock.now < deadline && PizzaSessionStopped() == 0 {
            var byte: UInt8 = 0
            let status = PizzaReadConfirmationByte(&byte)
            if status == 0 { continue }
            guard status == 1 else {
                print(tr("터미널 입력을 읽지 못했습니다."))
                return false
            }
            if byte == 10 {
                guard !line.isEmpty, line == Array(command.confirmation.utf8) else {
                    if !line.isEmpty { print(tr("확인 문구가 일치하지 않습니다.")) }
                    return false
                }
                return ContinuousClock.now < deadline && PizzaSessionStopped() == 0
            }
            guard line.count < 10 else {
                print(tr("확인 문구가 너무 깁니다."))
                return false
            }
            line.append(byte)
        }
        if PizzaSessionStopped() == 0 { print(tr("입력 대기 시간이 지났습니다.")) }
        return false
    }

    static func main() {
        let args=Array(CommandLine.arguments.dropFirst())
        if args == ["--control"] {
            guard getppid()==1,
                  ProcessInfo.processInfo.environment["PIZZA_PROTOCOL"] == String(ChargePlatform.revision),
                  PizzaSessionReady()==1, PizzaSessionInstallSignals()==1 else { return }
            ChargeSupervisor().run()
            return
        }
        if args == ["--probe"] {
            show(snapshot(false,privileged:false))
            return
        }
        // Only the authenticated, watched controller can own a long session.
        if args.first == "--automatic" || args == ["--install-auto"] || args == ["--observe-50"] {
            print(tr("상시 관리에는 최신 Pizza 도우미를 사용하세요."))
            exit(3)
        }
        if args == ["--remove-auto"] {
            guard isatty(STDIN_FILENO)==1, isatty(STDOUT_FILENO)==1, getuid()==0, geteuid()==0 else { exit(2) }
            do { try Auto50.remove() }
            catch { print(tr("도우미 등록 또는 제거 실패 · 기존 관측과 설치 상태를 확인하세요."),error); exit(5) }
            return
        }
        guard let command=SessionCommand(args), isatty(STDIN_FILENO)==1, isatty(STDOUT_FILENO)==1,
              PizzaSessionReady()==1, PizzaSessionInstallSignals()==1 else {
            print(tr("실행 보류 · 지원되는 맥과 대화형 관리자 승인이 필요합니다."))
            exit(2)
        }
        guard command == .check || (SessionInput.supported && PizzaPowerInterface()==1) else {
            print(tr("검증되지 않은 macOS 환경 · 시스템 설정에서 한도를 확인하세요."))
            exit(3)
        }
        let initial=snapshot(true,privileged:true)
        show(initial)
        if command == .check {
            print(tr("읽기 전용 관리자 점검을 마쳤습니다. 충전 설정을 변경하지 않았습니다."))
            return
        }
        let journal=SessionJournal.inspect()
        switch command {
        case .verify75:
            guard journal == .absent, initial.readyFor75 else {
                print(tr("시작 보류 · 80% 설정과 등록, 잔량 80%, 전류 0 mA 및 센서 상태를 확인하세요.")); exit(3)
            }
            print(tr("75% 등록 점검 · 한 번만 요청하고 확인 즉시 80% 복원을 시도합니다."))
            print(tr("등록 대기는 최대 60초입니다. 어댑터가 연결돼 있어도 방전될 수 있습니다."))
            print(tr("복원 확인까지 앱과 터미널을 열어 두세요. 중단 요청은 Control+C 한 번입니다."))
        case .observe50: exit(3)
        case let .trial(n,down):
            guard journal == .absent else { print(tr("이전 시험의 복구 기록을 확인하세요.")); exit(3) }
            if let why = initial.blocked(target:n,descent:down) { print(tr("시작 보류 · ")+why); exit(3) }
            print(tr("비공식 \(n)% 한도 시험 · 최대 4시간 · 종료 시 80% 복원 시도"))
            if down { print(tr("어댑터를 연결한 채로 배터리 잔량이 \(n)%까지 줄어들 수 있습니다.")) }
            print(tr("실행 중 창을 닫지 마세요. 중단은 Control+C 한 번입니다. 강제 종료나 재부팅 후 수동 복구가 필요할 수 있습니다."))
        case .recover:
            guard case let .record(r)=journal else { print(tr("확인 가능한 복원 대상이 없습니다.")); exit(3) }
            if r.phase == .external {
                print(tr("외부 변경 기록이 있어 한도를 변경하지 않습니다. 저장값과 등록값이 모두 80%이면 기록만 정리합니다."))
            } else {
                print(tr("이전 \(r.target)% 시험의 기록을 확인했습니다. 기존 80%로만 복원을 시도합니다."))
            }
        case .check: return
        }
        print(tr("동의하면 \(command.confirmation) 입력 후 Return을 누르세요. 그냥 Return을 누르면 취소합니다."))
        guard confirmed(command),PizzaSessionStopped()==0 else { print(tr("취소했습니다.")); return }
        let pulse=SessionPulse(command:command)
        if command.target != nil {
            for _ in 0..<40 {
                if pulse?.alive == true || PizzaSessionStopped() != 0 { break }
                Thread.sleep(forTimeInterval:0.25)
            }
            guard pulse?.alive == true else { print(tr("Pizza 앱과 연결되지 않아 시작하지 않았습니다.")); exit(4) }
        }
        do {
            let store=try SessionJournal()
            guard store.load()==journal else { print(tr("다른 설정 변경 감지 · 시작하지 않았습니다.")); exit(4) }
            let port=MacSession(store,pulse)
            let engine=SessionEngine(port:port)
            switch command {
            case .verify75: engine.startRegistrationCheck75()
            case .observe50: exit(3)
            case let .trial(n, down): engine.start(target:n, descent:down)
            case .recover: engine.recover(firstReading:initial)
            case .check: return
            }
            var prior="", counter=0, printed75=false
            if command == .verify75 && engine.result == .waiting {
                engine.tick(stop:PizzaSessionStopped() != 0 || pulse?.alive != true)
            }
            while true {
                if let seen = engine.registration75, !printed75 {
                    print(tr("75% 등록 확인 · "),terminator:"")
                    show(seen)
                    printed75 = true
                }
                if prior != engine.reason || counter % 6 == 0 {
                    print(engine.reason)
                    prior=engine.reason
                    if engine.result.running, let sample = engine.lastObservation {
                        print(tr("판정에 사용한 측정값 · "), terminator: "")
                        show(sample)
                    }
                }
                guard engine.result.running else { break }
                let steps = command == .verify75 ? (engine.result == .waiting ? 2 : 4) : 20
                for _ in 0..<steps {
                    if engine.result != .restoring && (PizzaSessionStopped() != 0 || pulse?.alive != true) { break }
                    Thread.sleep(forTimeInterval:0.5)
                }
                engine.tick(stop:PizzaSessionStopped() != 0 || pulse?.alive != true)
                counter += 1
            }
            if command == .verify75 {
                if !printed75 { print(tr("75% 등록 미확인 · 한도 적용 성공으로 판정하지 않습니다.")) }
                if engine.result == .restored, let final = engine.lastObservation {
                    print(tr("최종 확인 · "), terminator:"")
                    show(final)
                    print(printed75 ? tr("75% 등록 및 80% 복원 확인 완료") : tr("기존 80%만 확인했습니다."))
                } else {
                    print(tr("80% 복원을 확인하지 못했습니다. 현재 한도와 복구 기록을 확인하세요."))
                }
            }
            if engine.hold.started {
                print(tr("관측 \(Int(engine.hold.elapsed/60))분 · \(engine.hold.assessment.summary)"))
            }
            if engine.result == .observing {
                if let sample = engine.lastObservation { show(sample) }
                print(tr("50% 장기 관측 시작 · Pizza에서 80% 복원 가능"))
                return
            }
            if engine.result != .restored {
                if store.load() != .absent { print(tr("복구 기록이 남았습니다. 충전 한도 화면에서 상태를 확인하세요.")) }
                exit(5)
            }
        } catch {
            print(tr("이미 시험이 실행 중이거나 복구 기록을 잠글 수 없습니다. 설정을 변경하지 않았습니다."))
            exit(6)
        }
    }
}
