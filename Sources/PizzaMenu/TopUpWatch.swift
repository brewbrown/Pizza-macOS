// SPDX-License-Identifier: MPL-2.0
#if PIZZA_NATIVE
import Foundation
import Darwin
import PizzaCore

@MainActor final class TopUpWatch {
    private var child:Process?
    private var command:FileHandle?
    var active:Bool { child?.isRunning == true }

    func arm(prior:Int,until:Date,onExit:@escaping @MainActor @Sendable ()->Void) async throws -> UUID {
        guard child == nil else { throw LimitError.occupied }
        let task=Process(), ready=Pipe(), control=Pipe(), id=UUID()
        task.executableURL=Bundle.main.bundleURL.appending(path:"Contents/Helpers/PizzaReturn")
        task.arguments=[id.uuidString,String(prior),String(until.timeIntervalSince1970)]
        task.standardInput=control
        task.standardOutput=ready
        task.standardError=FileHandle.nullDevice
        let handle=control.fileHandleForWriting
        guard fcntl(handle.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw LimitError.unavailable }
        try task.run()
        child=task
        command=handle
        let input=ready.fileHandleForReading
        let ok=await Task.detached {
            var p=pollfd(fd:input.fileDescriptor,events:Int16(POLLIN),revents:0)
            var byte:UInt8=0
            return poll(&p,1,9000)>0 && Darwin.read(p.fd,&byte,1)==1 && byte==1
        }.value
        guard ok,task.isRunning else { stop(); throw LimitError.unavailable }
        task.terminationHandler={ [weak self] finished in
            Task { @MainActor in
                guard let self, self.child === finished else { return }
                self.child=nil
                self.command=nil
                onExit()
            }
        }
        return id
    }

    func stop() {
        child=nil
        try? command?.write(contentsOf:Data([120]))
        try? command?.close()
        command=nil
    }
}
#endif
