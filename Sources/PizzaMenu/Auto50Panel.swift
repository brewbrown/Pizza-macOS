// SPDX-License-Identifier: MPL-2.0
#if PIZZA_NATIVE
import Foundation
import SwiftUI
import PizzaCore

extension Model {
    var observationID:UUID? {
        guard case .record(let r)=sessionJournal, r.phase == .observing,
              LimitCatalog.trialLevels.contains(r.target) else { return nil }
        return r.id
    }
    func updateAuto50() {
        let old=FileManager.default.fileExists(atPath:"/Library/LaunchDaemons/local.pizza.auto50.plist")
        if autoInstalled != old { autoInstalled=old }
        if guardedSession != observationID && !controlBusy {
            guardedSession=nil
            resumeOffer=nil
        }
        // A second helper must never independently replay a receipt.
    }
    func removeLegacyAuto50() {
        guard !busy, !controlBusy, sessionCommand == nil else { return }
        openSessionLauncher("remove-auto")
        sessionMessage=tr("터미널에서 승인 후 다시 확인하세요. 현재 한도는 바뀌지 않습니다.")
    }
}

struct Auto50Panel:View {
    @ObservedObject var m:Model
    var body:some View {
        if m.autoInstalled {
            VStack(alignment:.leading,spacing:6) {
                Text(tr("이전 50% 자동 재적용 도우미")).bold()
                Text(tr("기존 도우미를 제거하고 80% 복원을 확인한 다음 새 도우미를 설치하세요."))
                Button(tr("이전 도우미 제거…")){ m.removeLegacyAuto50() }
            }.font(.callout)
        }
    }
}
#endif
