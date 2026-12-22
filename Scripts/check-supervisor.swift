// SPDX-License-Identifier: MPL-2.0
// Standalone integration fixture. Compile with Native/ChargeSupervisor.swift and OwnerEvents.h.
// Never link the privileged adapter, launchd control socket, or any hardware writer.
import Foundation
import Darwin
import PizzaCore

enum Fixture {
    static let directory=FileManager.default.currentDirectoryPath+"/"
    static let live=directory+"client.active",pending=directory+"client.pending"
    static var candidate=false, transferred=false
    static func readTicket(_ path:String)->UpdateTicket? {
        guard let text=try? String(contentsOfFile:path,encoding:.utf8) else { return nil }
        return UpdateTicket(text)
    }
    static var result:PizzaCore.SessionJournal.Result.State?
    static let owner=Process()
    static let input=Pipe()
    static var queue:Int32 = -1
    static var signal:[Int32]=[-1,-1]
    static var response:Int32 = -1
    static var next=0
    static var limit=80
    static var writes=[Int]()
    static var journal=JournalView.absent
    static let scenario=CommandLine.arguments[1]
    static let build:String? = ChargePlatform.requiredBuild
    static let firmware:String? = scenario == "unsupported" ? "unreviewed" : ChargePlatform.requiredFirmware
    static var supported:Bool { ChargePlatform.accepts(build:build, firmware:firmware) }
    static var expectsRefusal:Bool { scenario == "refuse" || scenario == "unsupported" }
    static func request(_ bytes:[UInt8])->Int32 {
        var pair:[Int32]=[-1,-1]
        precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0)
        precondition(bytes.withUnsafeBytes { write(pair[0],$0.baseAddress,bytes.count) }==bytes.count)
        response=pair[0]
        return pair[1]
    }
    static func receive(_ expected:UInt8) {
        var reply:UInt8=0
        precondition(read(response,&reply,1)==1 && reply==expected,"unexpected reply \(reply)")
        close(response)
    }
}
final class SessionJournal {
    static func inspect()->JournalView { Fixture.journal }
    init() throws {}
    func report(_ state:PizzaCore.SessionJournal.Result.State) throws { Fixture.result=state }
    func load()->JournalView { Fixture.journal }
}
final class MacSession:SessionPort {
    var control:Int32 = -1
    var orphan=false
    var active:Bool { true }
    init(_ store:SessionJournal,_ pulse:SessionPulse?) {}
    func load()->JournalView { Fixture.journal }
    func replace(_ expected:SessionReceipt?,with next:SessionReceipt?) throws {
        precondition(load()==(expected.map(JournalView.record) ?? .absent))
        Fixture.journal=next.map(JournalView.record) ?? .absent
    }
    func change(_ expected:Int,to next:Int)->Int {
        precondition(expected==Fixture.limit)
        Fixture.writes.append(next)
        Fixture.limit=next
        return 1
    }
    func read()->SessionInput {
        let date=Date()
        let obj:[String:Any]=["date":date.timeIntervalSinceReferenceDate,"percent":80,"onAC":true,
          "externalConnected":true,"charging":false,"milliamps":0,"temperatureC":32.0,
          "temperatureSource":"AppleSmartBattery.Temperature","registryUpdatedAt":date.timeIntervalSinceReferenceDate]
        let data=try! JSONSerialization.data(withJSONObject:obj)
        let sample=try! JSONDecoder().decode(Sample.self,from:data)
        return SessionInput(time:date,uptime:ProcessInfo.processInfo.systemUptime,sample:sample,
            registration:.limit(Fixture.limit),full:.notObserved,normal:true,available:true,value:Fixture.limit)
    }
}
func PizzaControlPins(_ current:String,_ candidate:String?) {}
func PizzaControlCandidate(_ fd:Int32)->Int32 { Fixture.candidate ? 1 : 0 }
func PizzaControlAlive(_ fd:Int32)->Int32 { Fixture.scenario=="rollback" ? 0 : 1 }
func PizzaTransferPrepare(_ fd:Int32)->Int32 { Fixture.scenario=="reject" ? 0 : 1 }
func PizzaTransferFinish(_ commit:Int32) { Fixture.transferred=commit==1 }
func PizzaPowerInterface()->Int32 { 1 }
func PizzaOtherController()->Int32 { 0 }
func PizzaConsoleUser()->UInt32 { 501 }
func PizzaSessionStopped()->Int32 { 0 }
func PizzaControlOwner(_ fd:Int32)->Int32 { 1 }
func PizzaControlDisarm() { PizzaEventsDetach(Fixture.queue,Fixture.owner.processIdentifier) }
func PizzaControlStart()->Int32 {
    precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&Fixture.signal)==0)
    Fixture.queue=PizzaEventsOpen(Fixture.signal[0])
    precondition(Fixture.queue>=0)
    return 1
}
func PizzaControlArm(_ fd:Int32)->Int32 {
    if Fixture.scenario=="refuse" { return 0 }
    return PizzaEventsWatch(Fixture.queue,Fixture.owner.processIdentifier)
}
func PizzaControlNext(_ timeout:Int32)->Int32 {
    if Fixture.scenario.hasPrefix("boot") {
        // A freshly started process must reconcile the record BEFORE accepting a command.
        precondition(timeout==0)
        return -1
    }
    defer { Fixture.next+=1 }
    if ["success","reject","rollback"].contains(Fixture.scenario),Fixture.next>=3,Fixture.next<=6 {
        guard case .record(let r)=Fixture.journal else { fatalError() }
        var id=r.id.uuid
        let bytes=withUnsafeBytes(of:&id){Array($0)}
        switch Fixture.next {
        case 3:
            Fixture.receive(2)
            let a=String(repeating:"a",count:40),b=String(repeating:"b",count:40)
            try! "\(a) \(a) \(b) \(r.id.uuidString) 9999".write(toFile:Fixture.pending,atomically:true,encoding:.utf8)
            return Fixture.request([60]+bytes)
        case 4:
            Fixture.receive(1)
            Fixture.candidate=true
            return Fixture.request([PizzaAction.restore.encode(target:50)!]+bytes)
        case 5:
            Fixture.receive(5)
            return Fixture.request([61]+bytes)
        case 6:
            let success=Fixture.scenario=="success"
            Fixture.receive(success ? 1 : 5)
            Fixture.candidate=false
            precondition(Fixture.transferred==success && (Fixture.readTicket(Fixture.live) != nil)==success)
            precondition(Fixture.limit==50 && Fixture.writes==[50] && r.phase == .observing)
            Fixture.input.fileHandleForWriting.closeFile()
            return PizzaEventsWait(Fixture.queue,Fixture.signal[0],Fixture.owner.processIdentifier,3)
        default: return -1
        }
    }
    switch Fixture.next {
    case 0: return Fixture.request([PizzaAction.apply.encode(target:50)!])
    case 1:
        if Fixture.expectsRefusal {
            Fixture.receive(Fixture.scenario=="unsupported" ? 3 : 5)
            return -1
        }
        Fixture.receive(1)
        precondition(Fixture.limit==50 && timeout == -1)
        return Fixture.request([4])
    case 2:
        Fixture.receive(1)
        var wrongID=UUID().uuid
        return Fixture.request([PizzaAction.restore.encode(target:50)!]+withUnsafeBytes(of:&wrongID){Array($0)})
    case 3:
        Fixture.receive(2)
        precondition(Fixture.limit==50)
        if Fixture.scenario=="external" { Fixture.limit=90 }
        if Fixture.scenario=="normal" {
            Fixture.input.fileHandleForWriting.closeFile()
        } else {
            precondition(Darwin.kill(Fixture.owner.processIdentifier,SIGKILL)==0)
        }
        let event=PizzaEventsWait(Fixture.queue,Fixture.signal[0],Fixture.owner.processIdentifier,3)
        precondition(event == -2)
        return event
    default:
        precondition(timeout==0)
        return -1
    }
}
@main enum TestSupervisor {
    static func main() throws {
        precondition(geteuid() != 0)
        precondition(Fixture.supported == (Fixture.scenario != "unsupported"))
        Fixture.owner.executableURL=URL(fileURLWithPath:"/bin/cat")
        Fixture.owner.standardInput=Fixture.input
        try Fixture.owner.run()
        if Fixture.scenario.hasPrefix("boot") {
            var prior=SessionReceipt(id:UUID(),target:50,started:Date().addingTimeInterval(-7200),phase:.observing)
            prior.protection=RecoveryScope(build:Fixture.build!,firmware:Fixture.firmware!,user:501,bootID:UUID())
            Fixture.limit = Fixture.scenario=="boot80" ? 80 : 50
            Fixture.journal = .record(prior)
        }
        ChargeSupervisor().run()
        if Fixture.expectsRefusal || Fixture.scenario.hasPrefix("boot") { Fixture.input.fileHandleForWriting.closeFile() }
        Fixture.owner.waitUntilExit()
        switch Fixture.scenario {
        case "boot50": precondition(Fixture.writes == [80] && Fixture.journal == .absent)
        case "boot80": precondition(Fixture.writes.isEmpty && Fixture.journal == .absent)
        case "refuse", "unsupported": precondition(Fixture.writes.isEmpty && Fixture.journal == .absent)
        case "external":
            precondition(Fixture.writes == [50] && Fixture.limit==90)
            guard case .record(let r)=Fixture.journal,r.phase == .external else { fatalError() }
        default: precondition(Fixture.writes == [50,80] && Fixture.journal == .absent)
        }
        if !Fixture.expectsRefusal {
            precondition(Fixture.result == (Fixture.scenario=="external" ? .external : .restored))
        }
        print("PASS",Fixture.scenario,"simulated writes",Fixture.writes)
    }
}
