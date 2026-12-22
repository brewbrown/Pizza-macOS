// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import PizzaCore

/// Only the launchd service can promote an installer ticket. No changes to
/// the preference, receipt, start time or recovery counters are made here.
final class UpdateTransfer {
    private let base:String
    private var current:String
    private var build:Int
    private var offer:UpdateOffer?

    init() {
        let env=ProcessInfo.processInfo.environment
        let pin=env["PIZZA_CLIENT_HASH"] ?? ""
        base=pin
        current=pin
        build=Int(env["PIZZA_CLIENT_BUILD"] ?? "") ?? 0
        if let live=UpdateTicket.read(UpdateTicket.active), live.base==pin, live.build>build {
            current=live.next
            build=live.build
        }
        PizzaControlPins(current,nil)
    }
    func cancel() {
        offer=nil
        PizzaControlPins(current,nil)
    }
    func handle(_ fd:Int32, _ op:UpdateRequest, id:UUID, watched:UUID?, authorized:(RecoveryScope)->Bool) -> UInt8 {
        guard watched==id, let store=try? SessionJournal(), case .record(let r)=store.load(),
              r.id==id, let scope=r.protection, scope.sameBoot(ChargePlatform.boot), authorized(scope) else { return 5 }
        if op == .cancel {
            guard PizzaControlOwner(fd)==1 else { return 5 }
            cancel()
            return 1
        }
        guard let ticket=UpdateTicket.read(UpdateTicket.pending),
              ticket.matches(base:base,current:current,build:build,receipt:r) else { return 5 }
        let process=ProcessInfo.processInfo
        if op == .offer {
            guard PizzaControlOwner(fd)==1 else { return 5 }
            offer=UpdateOffer(ticket,uptime:process.systemUptime,date:Date())
            PizzaControlPins(current,ticket.next)
            return 1
        }
        guard let offer, PizzaControlCandidate(fd)==1 else { return 5 }
        defer { cancel() }
        let port=MacSession(store,nil)
        port.control=fd
        let x=port.read()
        guard offer.valid(ticket,uptime:process.systemUptime,date:Date()),
              x.value==r.target, x.registration == .limit(r.target),
              x.blocked(target:r.target,descent:false,starting:false)==nil,
              store.load() == .record(r), PizzaTransferPrepare(fd)==1 else { return 5 }
        // All fallible setup precedes the atomic commit. Service requests and
        // owner events are serialized on this thread. The new watch is live.
        var committed=false
        defer { PizzaTransferFinish(committed ? 1 : 0) }
        let temp=UpdateTicket.directory+"client."+UUID().uuidString
        let file=open(temp,O_CREAT|O_WRONLY|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard file>=0 else { return 5 }
        defer { close(file); if !committed { unlink(temp) } }
        let data=Data(ticket.text.utf8)
        guard data.withUnsafeBytes({ write(file,$0.baseAddress,$0.count) })==data.count,
              fchmod(file,0o644)==0, fsync(file)==0, PizzaControlAlive(fd)==1,
              PizzaSessionStopped()==0, authorized(scope),
              offer.valid(UpdateTicket.read(UpdateTicket.pending),uptime:process.systemUptime,date:Date()),
              rename(temp,UpdateTicket.active)==0 else { return 5 }
        committed=true
        current=ticket.next
        build=ticket.build
        return 1
    }
}
