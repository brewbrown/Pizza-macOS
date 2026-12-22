// SPDX-License-Identifier: MPL-2.0
import AppKit
import PizzaCore
import SwiftUI

/// A non-activating panel keeps the sampling loop live and does not steal
/// keyboard focus or activate a restore action while the user is typing.
@MainActor final class ObservationPanel {
    private var panel: NSPanel?
    private var previous = Set<ObservationWarning>()

    func display(_ warnings: Set<ObservationWarning>) {
        guard warnings != previous else { return }
        let newAlerts = warnings.subtracting(previous)
        let escalation = newAlerts.contains(.critical)
        let shouldShow = escalation || newAlerts.contains {
            $0 != .serious || !previous.contains(.critical)
        }
        previous = warnings
        guard !warnings.isEmpty else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        guard shouldShow || panel?.isVisible == true else { return }
        let window = panel ?? NSPanel(contentRect: NSRect(x:0,y:0,width:380,height:200),
            styleMask:[.titled,.closable,.nonactivatingPanel], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.title = tr("Pizza · 배터리 점검")
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        let thermal = warnings.contains(where: { $0.isThermal })
        let view = NSHostingView(rootView: VStack(alignment:.leading, spacing:12) {
            Label(thermal ? tr("시스템 발열 경고") : tr("충전 상태를 확인하세요"),
                  systemImage:thermal ? "thermometer.high" : "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(thermal ? Color.red : Color.orange)
            ForEach(ObservationWarning.allCases.filter { warnings.contains($0) }, id: \.rawValue) { warning in
                Text(warning.title).fixedSize(horizontal:false, vertical:true)
            }
            Text(tr("자동 재적용 상태와 실제 등록값은 충전 한도에서 확인하세요."))
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button(tr("확인")) { [weak window] in window?.orderOut(nil) } }
        }.padding(18).frame(width:380))
        window.contentView = view
        window.setContentSize(view.fittingSize)
        if panel == nil { window.center() }
        panel = window
        if shouldShow {
            NSSound.beep()
            window.orderFrontRegardless()
        }
    }
}
