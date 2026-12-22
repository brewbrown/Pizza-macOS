// SPDX-License-Identifier: MPL-2.0
import Foundation
import SwiftUI
import PizzaCore

/// Presentation only. A command starts the clock, never a refresh or a slider preview.
struct LimitChangeNotice: Equatable {
    let previous: Int
    let target: Int
    let start: ContinuousClock.Instant
    var supervised = false
    var deadline: ContinuousClock.Instant { start.advanced(by: .seconds(supervised ? 300 : 120)) }

    func progress(manual: Int, registration: PowerRegistration, now: ContinuousClock.Instant) -> String {
        let seconds = max(0,start.duration(to:now).components.seconds)
        let elapsed = String(format:"%lld:%02lld",seconds/60,seconds%60)
        let stage: String
        if registration == .limit(target) {
            stage = tr("\(target)% 등록 · 저장 확인 중")
        } else if manual == target {
            stage = tr("\(target)% 저장 · macOS 등록 ") + (seconds >= 120 ? tr("지연") : tr("대기"))
        } else {
            stage = tr("\(target)% 요청 · 저장 확인 중")
        }
        return stage + "  " + elapsed
    }
    var title: String { tr("\(target)% 한도 적용 중") }

    func pending(manual: Int, registration: PowerRegistration, now: ContinuousClock.Instant, helperActive: Bool = false) -> Bool {
        if now >= start.advanced(by:.seconds(120)) {
            guard supervised, helperActive, manual == target, previous == 80, target < 80,
                  registration == .limit(80) || registration == .none || registration == .unknown else { return false }
        }
        guard start <= now, now < deadline, previous != target,
              manual == previous || manual == target else { return false }
        switch registration {
        case .ambiguous: return false
        case .unknown: return true
        case .none: return manual != 100 || target != 100
        case .limit(let value):
            guard value == previous || value == target else { return false }
            return manual != target || value != target
        }
    }

    static func signalWarning(trendConflict: Bool, agreement: LimitAgreement, applying: Bool) -> Bool {
        trendConflict || agreement == .multiple || (agreement == .inconsistent && !applying)
    }
}

extension Model {
    func beginLimitNotice(target: Int, supervised: Bool = false) {
        flowPendingSince = nil
        limitNotice = nil
        guard let prior = reading?.systemLimit, prior != target, !agreement.conflict else { return }
        let notice = LimitChangeNotice(previous: prior, target: target, start: .now, supervised: supervised)
        limitNotice = notice
        // Publish the deadline even when the dashboard is closed. No extra sensor reads.
        Task { @MainActor [weak self] in
            try? await Task.sleep(until: notice.deadline, clock: .continuous)
            if self?.limitNotice == notice { self?.limitNotice = nil }
        }
    }

    private var activeRegistrationWait: Bool {
        guard controlBusy, case .record(let r)=sessionJournal else { return false }
        return r.phase == .active && r.target == limitNotice?.target
    }

    var applyingLimit: String? {
        guard let notice = limitNotice, connected, !problem, !sleepingNow,
              !trendConflict, fullRequest != .requested, let reading,
              reading.outcome != .uncertain, reading.topUpExpiresAt == nil,
              notice.pending(manual: reading.systemLimit, registration: registration, now: .now, helperActive: activeRegistrationWait)
        else { return nil }
        return notice.title
    }

    func reconcileLimitNotice() {
        // Never reuse a completed transition to hide a later external change.
        if let notice=limitNotice, applyingLimit == nil {
            if reading?.systemLimit == notice.target, registration == .limit(notice.target) {
                flowPendingSince = Date()
            }
            limitNotice = nil
        }
    }

    var awaitingCurrent: Bool {
        guard let stamp=flowPendingSince, let update=live.sample?.registryUpdatedAt else { return false }
        return update < stamp
    }

    var displayedControlNote: String { displayedControlMessage.detail }

    var displayedControlMessage: PanelNotice {
        if let notice=limitNotice, applyingLimit != nil, let reading {
            return PanelNotice(notice.progress(manual:reading.systemLimit, registration:registration, now:.now))
        }
        guard controlNote.isEmpty, !armedLimit, !controlBusy, let target=managedTarget,
              case .record(let record)=sessionJournal, guardedSession == record.id else { return controlMessage }
        guard confirmedLimit == target else { return PanelNotice(tr("\(target)% 한도 확인 중")) }
        let flow = awaitingCurrent ? PanelNotice(tr("새 전류 측정 대기")) : flowNotice
        return PanelNotice(tr("\(target)% 등록 확인 · \(flow.detail)"),
                           summary: tr("\(target)% 등록 확인 · \(flow.summary)"))
    }
}

struct LimitProgressView: View {
    @ObservedObject var m: Model
    var body: some View {
        TimelineView(.periodic(from:.now, by:1)) { _ in
            HStack(spacing:6) {
                ProgressView().controlSize(.mini)
                Text(m.displayedControlNote).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }
}
