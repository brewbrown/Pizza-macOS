// SPDX-License-Identifier: MPL-2.0
#if PIZZA_NATIVE
import AppKit
import Security
import PizzaCore
import UniformTypeIdentifiers

enum InstalledControl {
    static var base:String? {
        guard let data=FileManager.default.contents(atPath:"/Library/LaunchDaemons/local.pizza.control.plist"),
              let plist=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              let env=plist["EnvironmentVariables"] as? [String:String],
              env["PIZZA_PROTOCOL"] == String(ChargePlatform.revision) else { return nil }
        return env["PIZZA_CLIENT_HASH"]
    }
    static var active:String? {
        guard let base else { return nil }
        if let t=UpdateTicket.read(UpdateTicket.active), t.base==base { return t.next }
        return base
    }
    static func verifies(_ url:URL, ticket:UpdateTicket) -> Bool {
        guard let bundle=Bundle(url:url), bundle.bundleIdentifier==PizzaPaths.nativeID,
              bundle.object(forInfoDictionaryKey:"PizzaControlProtocol") as? Int == ChargePlatform.revision,
              bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String == String(ticket.build) else { return false }
        var code:SecStaticCode?
        var rule:SecRequirement?
        return SecStaticCodeCreateWithPath(url as CFURL,[],&code)==errSecSuccess && code != nil &&
            SecRequirementCreateWithString("cdhash H\"\(ticket.next)\"" as CFString,[],&rule)==errSecSuccess && rule != nil &&
            SecStaticCodeCheckValidity(code!,SecCSFlags(rawValue:kSecCSCheckNestedCode|kSecCSStrictValidate),rule)==errSecSuccess
    }
}

extension Model {
    var canTransfer:Bool {
        controlInstalled && !controlBusy && !busy && !waiting && !sleepingNow &&
        !needsAttention && !armedLimit && !draggingLimit && !checkingGuard &&
        sessionCommand == nil && !trial.started && !problem && !observationAttention &&
        protectionIssue == nil && guardedSession != nil && guardedSession == observationID &&
        confirmedLimit == managedTarget && fullRequest == .notObserved && !heat.blocked
    }
    func selectUpdate() {
        guard canTransfer else { return }
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.applicationBundle]
        panel.allowsMultipleSelection=false
        panel.message=tr("새 버전 폴더에서 PizzaUpdate.pkg를 먼저 승인한 뒤 같은 폴더의 Pizza.app을 선택하세요.")
        panel.prompt=tr("한도 유지하고 업데이트")
        guard panel.runModal() == .OK, let url=panel.url else { return }
        guard canTransfer, case .record(let r)=sessionJournal, let base=InstalledControl.base,
              let pin=clientHash, let build=Int(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""),
              let ticket=UpdateTicket.read(UpdateTicket.pending),
              ticket.matches(base:base,current:pin,build:build,receipt:r),
              InstalledControl.verifies(url,ticket:ticket) else {
            controlNote=tr("서명 승인과 호환 버전을 확인하세요. 기존 앱이 계속 관리합니다.")
            return
        }
        controlBusy=true
        controlNote=tr("기존 한도 유지 중 · 새 앱 확인 중")
        Task {
            defer { controlBusy=false }
            guard await Task.detached(operation:{ UpdateRequest.offer.send(r.id) }).value == 1 else {
                controlNote=tr("인계 요청 거절 · 기존 앱 유지")
                return
            }
            let config=NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance=true
            config.arguments=["--pizza-claim",r.id.uuidString]
            // Do not wait on the launch completion callback: it can itself wait
            // for the successor to finish acquiring the single-instance lock.
            NSWorkspace.shared.openApplication(at:url,configuration:config) { _,_ in }
            let deadline=ContinuousClock.now.advanced(by:.seconds(31))
            while ContinuousClock.now < deadline {
                if UpdateTicket.read(UpdateTicket.active)==ticket { exit(EXIT_SUCCESS) }
                try? await Task.sleep(for:.milliseconds(150))
            }
            _=await Task.detached { UpdateRequest.cancel.send(r.id) }.value
            if UpdateTicket.read(UpdateTicket.active)==ticket { exit(EXIT_SUCCESS) }
            controlNote=tr("새 버전 인계 실패 · 기존 앱에서 관리 중")
        }
    }
}
#endif
