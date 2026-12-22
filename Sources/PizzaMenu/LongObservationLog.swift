// SPDX-License-Identifier: MPL-2.0
import AppKit
import Foundation
import PizzaCore

@MainActor final class LongObservationLog {
    private var last: String?
    private var hour: Int?
    private var session: UUID?
    private var minimum: Int?
    private var maximum: Int?

    func record(_ id: UUID, state: String, sample: Sample?, event: String?, registeredAt: Date?, limitCheckedAt: Date?) throws {
        if session != id {
            session = id
            last = nil
            hour = nil
            minimum = nil
            maximum = nil
        }
        let now = Date()
        let currentHour = Int(now.timeIntervalSince1970 / 3600)
        let newHour = hour != currentHour
        guard newHour || last != state || event != nil else { return }
        let directory = PizzaPaths.observations
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: id.uuidString + ".jsonl")
        var data: [String: Any] = ["date": ISO8601DateFormatter().string(from: now), "state": state]
        let percent = sample?.percent
        let formatter = ISO8601DateFormatter()
        if let event { data["event"] = event }
        if let sample {
            data["sampleAt"] = formatter.string(from: sample.date)
            if let at = sample.registryUpdatedAt { data["batteryUpdatedAt"] = formatter.string(from: at) }
            if let t=sample.temperatureC,t.isFinite { data["temperatureC"]=t }
            if let issue = sample.temperatureIssue { data["temperatureIssue"] = issue.rawValue }
            if let current = sample.milliamps { data["milliamps"] = current }
        }
        if let registeredAt { data["registrationCheckedAt"] = formatter.string(from: registeredAt) }
        if let limitCheckedAt { data["limitCheckedAt"] = formatter.string(from: limitCheckedAt) }
        if newHour, let hour, let minimum, let maximum {
            data["previousObservedHourUTC"] = hour
            data["minimumPercent"] = minimum
            data["maximumPercent"] = maximum
        }
        var bytes = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
        bytes.append(10)
        if FileManager.default.fileExists(atPath: url.path) {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: bytes)
        } else {
            try bytes.write(to: url, options: .atomic)
        }
        hour = currentHour
        if newHour { minimum = nil; maximum = nil }
        if let percent {
            minimum = min(minimum ?? percent, percent)
            maximum = max(maximum ?? percent, percent)
        }
        last = state
    }
}

extension Model {
    func logLongObservation(_ event: String? = nil) {
        let id:UUID
        let managing:Bool
        if case let .record(receipt) = sessionJournal, receipt.phase == .observing {
            id=receipt.id; managing=true
        } else {
            id=passiveID; managing=false
            if longObservationLowBattery { longObservationLowBattery=false }
        }
        let candidate = event == "wake" ? nil : live.sample
        let firstAfterWake = wakeGate.accepts(candidate)
        let row = wakeGate.waiting && !firstAfterWake ? nil : candidate
        // Receipt target, cached preference and live registration are separate evidence.
        let floor = observationWokeAt ?? Date.distantPast
        let manualDate = connected && !waiting ? reading?.checkedAt : nil
        let limitTime = manualDate.flatMap { $0 >= floor ? $0 : nil }
        let registrationTime = registeredAt.flatMap { $0 >= floor ? $0 : nil }
        let limit = limitTime != nil ? systemTitle : "unknown"
        let registered = registrationTime != nil ? String(describing: registration) : "unknown"
        let override = event == "wake" ? "unknown" : String(describing: fullRequest)
        var warnings = observationWarnings
        if event == nil {
            let now = Date()
            let manualFresh = limitTime.map { (0...720).contains(now.timeIntervalSince($0)) } == true
            let serviceFresh = registrationTime.map { (0...100).contains(now.timeIntervalSince($0)) } == true
            warnings = observationWatch.evaluate(id:id, uptime:ProcessInfo.processInfo.systemUptime,
                heat:heat.state, row:trendConflict ? nil : row, manual:manualFresh ? reading?.systemLimit : nil,
                registration:serviceFresh ? registration : .unknown, override:fullRequest, managing50:managing, target:managedTarget ?? 50)
        }
        var base = "limit=\(limit) registered=\(registered) override=\(override)"
        if let target=managedTarget { base += " target=\(target)" }
        if !warnings.isEmpty {
            base += " warnings=" + warnings.map(\.rawValue).sorted().joined(separator:",")
        }
        let state: String
        if let row {
            let direction = row.milliamps.map { $0 < 0 ? "discharge" : $0 > 0 ? "positive" : "idle" } ?? "unknown"
            state = "\(base) level=\(row.percent) plugged=\(String(describing: row.externalConnected)) charging=\(row.charging) current=\(direction)"
        } else {
            state = base + " sensor=unavailable"
        }
        var loggedEvent = firstAfterWake ? "wakeSample" : event
        if loggedEvent == nil && observationWarnings.contains(.log) {
            loggedEvent = "logWriteResumed"
        }
        // Waiting for a post-wake timestamp must never suppress the low-battery warning.
        if managing, event == nil, let candidate {
            let needsAlert = Care.needsLongObservationLowBatteryAlert(candidate)
            if needsAlert && !longObservationLowBattery {
                NSSound.beep()
                NSApp.requestUserAttention(.criticalRequest)
                loggedEvent = firstAfterWake ? "wakeSampleLowBatteryWithoutVerifiedCharging" : "lowBatteryWithoutVerifiedCharging"
                Task { @MainActor in
                    self.showLongObservationRecoveryAlert(for: id)
                }
            }
            if longObservationLowBattery != needsAlert { longObservationLowBattery = needsAlert }
        }
        do {
            try longObservationLog.record(id, state: state, sample: row, event: loggedEvent,
                registeredAt: registrationTime, limitCheckedAt: limitTime)
            if firstAfterWake { wakeGate.reset() }
        }
        catch { warnings.insert(.log) }
        if warnings != observationWarnings {
            observationWarnings = warnings
            observationPanel.display(warnings)
        }
    }
    private func showLongObservationRecoveryAlert(for id: UUID) {
        guard longObservationLowBattery,
              case let .record(receipt) = SessionJournal.inspect(),
              receipt.id == id, receipt.phase == .observing else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("잔량 30% 이하 · 충전 미확인")
        alert.informativeText = tr("어댑터와 실제 충전 상태를 확인하세요. 80%로 복원할 수 있습니다.")
        let continueButton = alert.addButton(withTitle: tr("관측 계속"))
        let restoreButton = alert.addButton(withTitle: tr("80% 복원…"))
        continueButton.keyEquivalent = "\r"
        restoreButton.keyEquivalent = ""
        if #available(macOS 14, *) { NSApp.activate() }
        guard alert.runModal() == .alertSecondButtonReturn,
              case let .record(current) = SessionJournal.inspect(),
              current.id == id, current.phase == .observing else { return }
        launchManaged(.recover)
    }

}
