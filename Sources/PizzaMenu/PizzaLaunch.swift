// SPDX-License-Identifier: MPL-2.0
import AppKit
import Darwin
import PizzaCore

@MainActor enum PizzaLaunch {
    private static var lock: MenuProcessLock?
    private static var previousLock: MenuProcessLock?

    static func isOtherCopy(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier != getpid() else { return false }
        switch app.bundleIdentifier {
        case PizzaPaths.nativeID, PizzaPaths.previewID: return true
        default:
            let executable = app.executableURL?.lastPathComponent
            return executable == "PizzaMenu" || Legacy036.matches(bundleID: app.bundleIdentifier, executable: executable)
        }
    }

    private static var existing: NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.isFinishedLaunching && isOtherCopy($0) }
    }

    #if PIZZA_NATIVE
    static var incomingID:UUID? {
        let args=CommandLine.arguments
        guard let index=args.firstIndex(of:"--pizza-claim"),args.indices.contains(index+1) else { return nil }
        return UUID(uuidString:args[index+1])
    }

    // Run before the model, history writer, menu or power observers start.
    static func acceptUpdate() -> UUID? {
        guard let id=incomingID else { return nil }
        guard let ticket=UpdateTicket.read(UpdateTicket.pending), ticket.session==id,
              ticket.next==clientHash, ticket.prior==InstalledControl.active,
              case .record(let r)=SessionJournal.inspect(), r.id==id, r.phase == .observing,
              InstalledControl.verifies(Bundle.main.bundleURL,ticket:ticket) else { exit(EXIT_FAILURE) }
        let result=UpdateRequest.claim.send(id)
        guard result==1 || UpdateTicket.read(UpdateTicket.active)==ticket else { exit(EXIT_FAILURE) }
        let deadline=ContinuousClock.now.advanced(by:.seconds(8))
        repeat {
            if let lease=try? acquireLocks() {
                lock=lease
                return id
            }
            usleep(50_000)
        } while ContinuousClock.now < deadline
        // After commitment the supervisor watches us. A failed launch must
        // trigger ordinary recovery instead of leaving an unmonitored limit.
        exit(EXIT_FAILURE)
    }
    #endif

    private static func acquireLocks() throws -> MenuProcessLock {
        let current = try MenuProcessLock(directory: PizzaPaths.support)
        previousLock = try Legacy036.reservePreviousMenu()
        return current
    }

    static func claimOrExit() {
        guard Legacy036.sessionIsClear else {
            stop(tr("이전 버전의 충전 기록을 확인하세요."), tr("기존 앱에서 관측과 복원을 마친 뒤 Pizza를 열어 주세요."))
        }
        #if PIZZA_NATIVE
        if incomingID != nil {
            guard !CommandLine.arguments.contains("--import-0.9.36") else { exit(EXIT_FAILURE) }
            return
        }
        #endif
        guard lock == nil else { return }
        do {
            lock = try acquireLocks()
        } catch Legacy036.TransitionError.unfinished {
            stop(tr("이전 버전의 복원이 남아 있습니다."), tr("기존 앱에서 충전 한도와 1회 완충을 확인하세요."))
        } catch MenuProcessLock.Failure.occupied {
            _ = existing?.activate(options: [])
            exit(EXIT_SUCCESS)
        } catch {
            stop(tr("Pizza의 실행 상태를 확인할 수 없습니다."),
                 tr("충전 설정은 변경하지 않았습니다. Pizza의 응용 프로그램 지원 폴더를 확인하세요."))
        }
        // Pre-0.9 copies do not hold the lease. Never quit them or assume ownership
        // of their recovery records.
        if existing != nil {
            stop(tr("Pizza가 이미 실행 중입니다."),
                 tr("기존 앱의 관측과 충전 설정을 확인하고 메뉴에서 종료한 뒤 새 버전을 여세요."))
        }
        if CommandLine.arguments.contains("--import-0.9.36") {
            do {
                try Legacy036.importPreferences()
                print(tr("Pizza 설정을 가져왔습니다. 충전 설정과 기록은 변경하지 않았습니다."))
                exit(EXIT_SUCCESS)
            } catch {
                stop(tr("이전 설정을 가져오지 못했습니다."), tr("이전 버전의 복원 상태와 이미 가져온 설정을 확인하세요."))
            }
        }
    }

    private static func stop(_ title: String, _ message: String) -> Never {
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: tr("닫기"))
        alert.runModal()
        exit(EXIT_FAILURE)
    }
}
