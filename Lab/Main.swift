// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

@main struct Desk60Lab {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--self-test"] { verifyLab(); return }
        if args.count == 2 && args[0] == "--replay" {
            guard let bytes = try? Data(contentsOf:URL(fileURLWithPath:args[1])),
                  let rows = try? TrialFile.decode(bytes), !rows.isEmpty else { print("Invalid trace"); exit(2) }
            var d = DeskSession()
            for row in rows { d.accept(row,now:row.date,override:.unknown) }
            print("updates=\(d.confirmedUpdates) acSeconds=\(Int(d.acSeconds)) idleSeconds=\(Int(d.idleSeconds)) chargingSeconds=\(Int(d.chargeSeconds)) starts=\(d.startCount)")
            return
        }
        #if PIZZA_DEVELOPMENT_BACKEND
        guard args.count == 1, ["--trial","--trial-with-descent","--recover"].contains(args[0]) else {
            print("Pizza 실험실 · 기본 상태에서는 아무것도 변경하지 않습니다.")
            return
        }
        guard labArmed() == 1 else {
            print("실행하지 않았습니다. 이 실험에는 macOS 27.2와 관리자가 직접 승인한 대화형 환경이 필요합니다.")
            exit(2)
        }
        if args[0] == "--recover" {
            guard labRecoverable() == 1 else { print("복원 대상이 확인되지 않습니다."); return }
            print("중단된 Pizza 시험의 60% 설정을 80%로 복구하려면 80을 입력하세요.")
            if readLine() == "80" { restore() }
            return
        }
        let lower = args[0] == "--trial-with-descent"
        var plan = Desk60Plan(lower ? .allowSingleDescent : .waitForSixty)
        print("macOS 비공식 60% 실험입니다. 다른 충전 제어를 먼저 종료하세요.")
        print("약 70분의 관측을 목표로 하며 최대 4시간 후 종료합니다. 절전 시 복원은 지연됩니다. 강제 종료나 전원 손실 시 설정이 남을 수 있습니다.")
        if lower { print("현재 60%보다 높으면 연결 중에도 macOS가 배터리를 소모할 수 있습니다.") }
        let token = lower ? "60-DESCENT" : "60-TRIAL"
        print("진행하려면 \(token)을 입력하세요. 그 외에는 취소합니다.")
        guard readLine() == token, labStopping()==0 else { return }
        run(&plan)
        #else
        print("관측 파일 재생 및 모의 시험 전용입니다.")
        #endif
    }
    #if PIZZA_DEVELOPMENT_BACKEND
    static func input(_ elapsed:Double) -> Desk60Plan.Input {
        let power = PowerRegistration.read()
        let saved = labSavedLimit()
        let signal = FullRequest.read()
        let row = Reader.read()
        let flow = DeskFlow.read(row,now:Date(),conflict:false)
        let heat = ProcessInfo.processInfo.thermalState
        let ready = (flow == .idle || flow == .charging || (flow == .current && elapsed > 0))
            && (heat == .nominal || heat == .fair)
        return .init(seconds:elapsed,setting:saved > 0 ? Int(saved) : nil,
                     registration:power,percent:row?.percent,ready:ready,
                     temporaryFull:signal,stopping:labStopping() != 0)
    }
    static func run(_ plan:inout Desk60Plan) {
        let clock = ContinuousClock()
        let start = clock.now
        var needsCheck = false
        defer {
            if needsCheck {
                let now = labSavedLimit()
                if plan.mayRestore(setting:Int(now)) { restore() }
                else if now == 80 { labObserveExternalChange(); print("현재 80%입니다.") }
                else { if now > 0 { labObserveExternalChange() }; print("설정이 다르거나 확인할 수 없어 덮어쓰지 않았습니다. 수동 한도를 확인하세요.") }
            }
        }
        while true {
            let elapsed = Double((clock.now-start).components.seconds)
            let x = input(elapsed)
            switch plan.next(x) {
            case .request60:
                var preflight = Desk60Plan(plan.approach)
                guard preflight.next(input(0)) == .request60 else { print("시작 조건이 변경됐습니다."); return }
                let result = labCommitLimit(80,60)
                needsCheck = result != 0
                guard result == 1 else { print("60% 저장 또는 통지를 확인하지 못했습니다."); return }
                print("60% 저장 확인. 시스템 등록과 실제 유지 상태는 별도로 확인합니다.")
            case .cancel: print("시작 또는 유지 조건을 충족하지 못해 중지합니다."); return
            case .outsideChange: labObserveExternalChange(); needsCheck = false; print("외부 한도 변경을 유지합니다."); return
            case .wait:
                if !plan.issued { print("현재 잔량이 60%를 초과해 요청하지 않았습니다."); return }
            case .finish: print("관측 시간이 끝났습니다. Pizza의 전류 및 전원 기록을 별도 검증하세요."); return
            case .observe: print("\(Int(elapsed))초 · 60% 등록 · 잔량 \(x.percent ?? -1)%")
            }
            for _ in 0..<20 {
                if labStopping() != 0 { return }
                Thread.sleep(forTimeInterval:1)
            }
        }
    }
    static func restore() {
        guard labCommitLimit(60,80)==1 else {
            print("80% 복원을 확인하지 못했습니다. 배터리 설정을 확인하세요."); return
        }
        for _ in 0..<18 {
            if labSavedLimit() != 80 { break }
            if PowerRegistration.read() == .limit(80) { print("80% 설정과 등록 확인"); return }
            Thread.sleep(forTimeInterval:5)
        }
        print("80% 저장을 확인했으나 현재 시스템 등록은 미확인입니다. 수동 한도를 확인하세요.")
    }
    #endif
}
