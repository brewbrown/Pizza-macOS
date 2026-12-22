// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import PizzaCore

// Runs as the initiating console user. No daemon, command socket, or future launch
// can replay this process's in-memory lease. It needs no files inside the old app.
private struct ReturnDriver: LimitDriver {
    let prior:Int
    static let modern = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    func snapshot() throws -> (LimitCatalog,Int) {
        var mask:Int32=0
        let value=Int(PizzaReturnSnapshot(&mask))
        guard value>=80 else { throw LimitError.unavailable }
        let levels=stride(from:40,through:100,by:5).filter { mask & (1 << (($0-40)/5)) != 0 }
        let trial=Self.modern && levels.contains(80)
        return (try LimitCatalog(native:levels,experimental:trial,supportsRange:trial),value)
    }
    func discover() throws -> LimitCatalog { try snapshot().0 }
    func read(_ catalog:LimitCatalog) throws -> Int {
        let (available,n)=try snapshot()
        guard available==catalog else { throw LimitError.changed }
        return n
    }
    func checkUser() throws {
        guard PizzaUserReady()==1, !Self.modern || ChargePlatform.compatible,
              SessionJournal.inspect() == .absent else { throw LimitError.conflict }
    }
    func write(_ level:Int,expecting:Int,using catalog:LimitCatalog) throws {
        guard level==prior, expecting==100, catalog.available.contains(level),
              TopUpRecovery.allowed(level:100,registration:.read(),full:.read(),modern:Self.modern)
        else { throw LimitError.conflict }
        try checkUser()
        guard PizzaReturnWrite(Int32(level))==0 else { throw LimitError.unavailable }
    }
}

@main private enum PizzaReturn {
    static func main() async {
        let args=CommandLine.arguments
        guard args.count==4, let id=UUID(uuidString:args[1]),let prior=Int(args[2]),
              [80,85,90,95].contains(prior),let end=Double(args[3]),end.isFinite else { exit(2) }
        let deadline=Date(timeIntervalSince1970:end)
        let remaining=deadline.timeIntervalSinceNow
        guard remaining>0, remaining<=10800 else { exit(2) }
        let stop=ContinuousClock.now.advanced(by:.seconds(remaining))
        let driver=ReturnDriver(prior:prior)
        let queue=PizzaReturnArm()
        guard queue>=0 else { exit(3) }
        alarm(10)
        guard (try? driver.checkUser()) != nil,
              let (list,n)=try? driver.snapshot(),n==prior,list.available.contains(100),
              TopUpRecovery.allowed(level:n,registration:.read(),full:.read(),modern:ReturnDriver.modern)
        else { exit(3) }
        alarm(0)
        var ready:UInt8=1
        guard Darwin.write(STDOUT_FILENO,&ready,1)==1 else { exit(3) }
        while deadline.timeIntervalSinceNow>0, ContinuousClock.now<stop {
            let event=PizzaReturnWait(queue,Int32(max(1,min(60,ceil(deadline.timeIntervalSinceNow)))))
            if event==0 { return }
            if event != -1 { break }
        }
        close(queue)
        let start=ContinuousClock.now
        var issued=false
        for delay in [0,5,30,120,300] {
            try? await Task.sleep(until:start.advanced(by:.seconds(delay)),clock:.continuous)
            alarm(22)
            defer { alarm(0) }
            do {
                let c=LimitController(driver:driver,storeURL:TopUpRecovery.journal) { restoring in
                    guard restoring else { throw LimitError.conflict }
                    try driver.checkUser()
                    let conflict=await MainActor.run { ChargeConflict.detect { _ in false } }
                    guard conflict==nil else { throw LimitError.conflict }
                }
                if !issued {
                    guard try await c.guardOwnsTopUp(id:id,prior:prior) else { return }
                    try TopUpRecovery.Notice.save(.pending,prior:prior)
                    try driver.checkUser()
                    let r=try await c.connectGuardedTopUp(id:id,prior:prior)
                    guard r.systemLimit==100, r.topUpReturnLimit==prior else {
                        try TopUpRecovery.Notice.save(.external,prior:prior)
                        return
                    }
                    guard TopUpRecovery.allowed(level:100,registration:.read(),full:.read(),modern:ReturnDriver.modern)
                    else { continue }
                    // After entering the transaction even a timeout permits only readback.
                    issued=true
                    let result=try await c.returnGuardedTopUp(id:id,prior:prior)
                    if result.outcome == .outsideChange {
                        try TopUpRecovery.Notice.save(.external,prior:prior)
                        return
                    }
                }
                try driver.checkUser()
                let (_,level)=try driver.snapshot()
                let reg=PowerRegistration.read()
                if level==prior && (reg == .limit(prior) || (!ReturnDriver.modern && reg == .unknown)) {
                    try TopUpRecovery.Notice.save(.restored,prior:prior)
                    return
                }
            } catch LimitError.pending {
                // The initiating app did not confirm the write. Never promote it here.
                break
            } catch { continue }
        }
        try? TopUpRecovery.Notice.save(.check,prior:prior)
        exit(4)
    }
}
