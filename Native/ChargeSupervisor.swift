// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import PizzaCore

/// One launchd service owns both the authenticated socket and the exit event.
/// It holds no journal lock while waiting. The socket remains usable for
/// manual restore, probe and anomaly recovery throughout the guarded session.
final class ChargeSupervisor {
    private let transfer = UpdateTransfer()
    private var watched:UUID?
    private var retry:UUID?
    private var retryStart:TimeInterval=0
    private var step=0
    private let delays:[TimeInterval]=[0,5,30,120,300]

    private func schedule(_ id: UUID) {
        if retry != id {
            retry=id
            retryStart=ProcessInfo.processInfo.systemUptime
            step=0
        }
    }
    private func disarm() {
        transfer.cancel()
        PizzaControlDisarm()
        watched=nil
    }
    private func checkOwnership() {
        let view=SessionJournal.inspect()
        if case .record(let r)=view, r.protection != nil, r.phase != .external {
            if watched==r.id && r.phase == .observing { return }
            disarm()
            schedule(r.id)
        } else {
            disarm()
            retry=nil
        }
    }
    private func authorized(_ scope:RecoveryScope) -> Bool {
        scope.permits(build:ChargePlatform.build,firmware:ChargePlatform.firmware,user:PizzaConsoleUser()) &&
        PizzaPowerInterface()==1 && PizzaOtherController()==0 && PizzaSessionStopped()==0
    }
    private func retryIfReady() -> Int32 {
        guard let id=retry else { return watched == nil ? 0 : -1 }
        let left=delays[step] - (ProcessInfo.processInfo.systemUptime-retryStart)
        if left>0 { return Int32(ceil(left)) }
        var outcome=SessionResult.restoring
        if let store=try? SessionJournal() {
            let port=MacSession(store,nil)
            port.orphan=true
            outcome=OrphanRecovery.step(port,expectedID:id,authorized:authorized)
            if outcome == .restored { try? store.report(.restored) }
            else if outcome == .external { try? store.report(.external) }
            else if outcome != .denied && (outcome != .restoring || step+1 == delays.count) {
                try? store.report(.check)
            }
            if case .record(let r)=store.load(), r.id==id, (r.recoveryChecks ?? 0)>=5 {
                if outcome == .restoring && step+1<delays.count { try? store.report(.check) }
                retry=nil
                return 0
            }
        }
        step+=1
        if outcome != .restoring || step>=delays.count {
            retry=nil
            return 0
        }
        return 1
    }
    func run() {
        guard PizzaControlStart()==1 else { exit(1) }
        if SessionInput.supported { checkOwnership() }
        while PizzaSessionStopped()==0 {
            let timeout=autoreleasepool { retryIfReady() }
            let fd=PizzaControlNext(timeout)
            switch fd {
            case -3: exit(1)
            case -2:
                if let id=watched { schedule(id) }
                disarm()
            case -1:
                if retry==nil && watched==nil { return }
            case -4: continue
            default:
                autoreleasepool {
                    var reply=handle(fd)
                    _=write(fd,&reply,1)
                    close(fd)
                }
            }
        }
        // A terminated supervisor must be restarted by launchd if the job
        // is still loaded. RunAtLoad handles an intervening system shutdown.
        if watched != nil || retry != nil { exit(1) }
    }

    private func handle(_ fd:Int32) -> UInt8 {
        var byte:UInt8=0
        guard read(fd,&byte,1)==1 else { return 0 }
        let update = UpdateRequest(rawValue:Int32(byte))
        // A staged app cannot use ordinary commands or authorize itself.
        guard (PizzaControlCandidate(fd)==1) == (update == .claim) else { return 5 }
        if let update {
            var token=UUID().uuid
            let count=withUnsafeMutableBytes(of:&token) { recv(fd,$0.baseAddress,$0.count,MSG_WAITALL) }
            guard count==16, SessionInput.supported else { return 0 }
            return transfer.handle(fd,update,id:UUID(uuid:token),watched:watched,authorized:authorized)
        }
        guard let request=PizzaAction.decode(byte) else { return 0 }
        guard SessionInput.supported, PizzaPowerInterface()==1 else { return 3 }
        if request.action == .probe {
            if let watched {
                guard PizzaControlOwner(fd)==1, case .record(let r)=SessionJournal.inspect(),
                      r.id==watched, r.phase == .observing else { return 5 }
            } else if case .record(let r)=SessionJournal.inspect(), r.phase == .observing {
                return 5
            }
            return 1
        }
        var expected:UUID?
        if request.action != .apply {
            var token=UUID().uuid
            let count=withUnsafeMutableBytes(of:&token) { recv(fd,$0.baseAddress,$0.count,MSG_WAITALL) }
            guard count==16 else { return 0 }
            expected=UUID(uuid:token)
        }
        guard let store=try? SessionJournal() else { return 2 }
        if let expected {
            guard case .record(let current)=store.load(),current.id==expected else { return 2 }
        }
        let port=MacSession(store,nil)
        port.control=fd
        let target=request.target
        let engine:SessionEngine
        switch request.action {
        case .probe:return 0
        case .apply:
            guard store.load() == .absent, watched==nil,
                  let build=ChargePlatform.build, let firmware=ChargePlatform.firmware,
                  let boot=ChargePlatform.boot, PizzaConsoleUser() != 0,
                  PizzaControlArm(fd)==1 else { return 5 }
            let scope=RecoveryScope(build:build,firmware:firmware,user:PizzaConsoleUser(),bootID:boot)
            guard authorized(scope), let level=port.read().sample?.percent else { disarm(); return 5 }
            engine=SessionEngine(port:port,scope:scope)
            engine.startLongObservation(target:target,descending:level>target)
        case .restore, .safetyRestore:
            guard case .record(let r)=store.load(),r.target==target else { return 2 }
            if let scope=r.protection, !authorized(scope) { return 5 }
            engine=SessionEngine(port:port)
            if request.action == .safetyRestore {
                guard watched==r.id, PizzaControlOwner(fd)==1 else { return 5 }
                engine.recoverIfUnsafe(target:target)
            } else { engine.recover(firstReading:port.read()) }
        case .resume:
            guard case .record(let r)=store.load(), let scope=r.protection, r.phase == .observing,
                  watched==r.id, r.target==target, PizzaControlOwner(fd)==1,
                  scope.sameBoot(ChargePlatform.boot),authorized(scope) else { return 5 }
            engine=SessionEngine(port:port,scope:scope)
            engine.resumeObservation(authorizedID:r.id,target:target)
        }
        // Check promptly when macOS registers synchronously. Preserve the
        // normal polling cadence for delayed service and recovery paths.
        var fastCheck = request.action == .apply && engine.result == .waiting
        while engine.result.running {
            Thread.sleep(forTimeInterval:fastCheck ? 0.25 : 2)
            fastCheck = false
            engine.tick(stop:PizzaSessionStopped() != 0 || !port.active)
        }
        let restoring=request.action == .restore || request.action == .safetyRestore
        if !restoring, engine.result == .observing, case .record(let r)=store.load(),
           r.phase == .observing, r.protection != nil {
            watched=r.id; retry=nil
            return 1
        }
        checkOwnership()
        return restoring && engine.result == .restored ? 1 : 2
    }
}
