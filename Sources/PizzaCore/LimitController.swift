// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin

public struct LimitReading: Sendable {
    public let systemLimit: Int
    public let restoreLimit: Int?
    public let checkedAt: Date
    public let outcome: Outcome
    /// A one-time full charge returns to the immediately preceding limit.
    /// restoreLimit independently records the original pre-Pizza setting.
    public let topUpExpiresAt: Date?
    public let topUpReturnLimit: Int?
    public let mayEndTopUpAutomatically: Bool
    public let mayRestoreAutomatically: Bool
    public enum Outcome: String, Sendable {
        case read, pending, uncertain, applied, unchanged, restored, outsideChange
    }
}

/// The journal represents a conditional right to restore one prior setting.
/// It never authorizes replaying a missed write after an app restart.
private struct Receipt: Codable {
    let catalog: LimitCatalog
    let original: Int
    let before: Int
    let target: Int
    let created: Date
    var confirmed: Bool
    // Optional so that v1 receipts from earlier builds remain readable.
    var requestID: UUID?
    var uncertain: Bool?
    var topUpExpiresAt: Date?
}

public enum TopUpError: Error, LocalizedError, Equatable, Sendable {
    case expired, active, manualRecovery

    public var errorDescription: String? {
        switch self {
        case .expired: tr("완충 종료 시각이 지났습니다. 새로 시작하세요.")
        case .active: tr("진행 중인 1회 완충을 먼저 종료하세요.")
        case .manualRecovery: tr("이전 실행에서 시작한 완충입니다. 한도를 확인한 후 직접 종료하세요.")
        }
    }
}

private enum LimitAction {
    case trial(Int, allowDescent: Bool), apply(Int), restore(automatically: Bool)
    case startTopUp(Date, UUID), endTopUp(automatically: Bool), guardedReturn(UUID, Int)
}

public actor LimitController {
    private let driver: any LimitDriver
    private let storeURL: URL
    private let validate: @Sendable (_ restoring: Bool) async throws -> Void
    private let retries: Int
    private let pause: Duration
    private var busy = false
    private var active: LimitCatalog?
    private var last: Int?
    private var snapshot: Data?
    // Never reload this authorization from disk on restart.
    private var localRequestID: UUID?

    public init(driver: any LimitDriver = DefaultLimitDriver(), storeURL: URL,
                retries: Int = 4, pause: Duration = .milliseconds(650),
                validate: @escaping @Sendable (Bool) async throws -> Void) {
        self.driver = driver
        self.storeURL = storeURL
        self.snapshot = try? Data(contentsOf: storeURL)
        self.validate = validate
        self.retries = max(1,min(10,retries))
        self.pause = pause
    }

    public func discover() throws -> LimitCatalog {
        guard !busy else { throw LimitError.occupied }
        active = nil
        last = nil
        return try driver.discover()
    }

    public func connect(_ accepted: LimitCatalog) throws -> LimitReading {
        guard !busy else { throw LimitError.occupied }
        let fd = try lockJournal()
        defer { Darwin.close(fd) }
        guard try driver.discover() == accepted else { throw LimitError.changed }
        active = accepted
        last = nil
        return try reconcile(accepted)
    }

    public func refresh() throws -> LimitReading {
        guard !busy else { throw LimitError.occupied }
        let fd = try lockJournal()
        defer { Darwin.close(fd) }
        return try reconcile(checkedCatalog())
    }

    private func checkedCatalog() throws -> LimitCatalog {
        guard let active, try driver.discover() == active else { throw LimitError.changed }
        return active
    }

    // Atomic replacement changes the receipt's inode. Lock a stable sibling
    // for the whole transaction, including validation and delayed readback.
    private func lockJournal() throws -> Int32 {
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw LimitError.saveFailed }
        let fd = Darwin.open(storeURL.appendingPathExtension("lock").path,
                             O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC,
                             mode_t(0o600))
        guard fd >= 0 else { throw errno == EWOULDBLOCK ? LimitError.occupied : LimitError.saveFailed }
        return fd
    }

    private func journalBytes() throws -> Data? {
        do { return try Data(contentsOf: storeURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        catch { throw LimitError.saveFailed }
    }

    private func requireSnapshot() throws {
        guard try journalBytes() == snapshot else { throw LimitError.stale }
    }

    private func load() throws -> Receipt? {
        guard let data = try journalBytes() else { snapshot = nil; return nil }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              LimitCatalog.levels.contains(receipt.original),
              [receipt.target, receipt.before].allSatisfy(receipt.catalog.acceptsReading)
        else { throw LimitError.saveFailed }
        if LimitCatalog.recordedTrialLevels.contains(receipt.target) || LimitCatalog.recordedTrialLevels.contains(receipt.before) {
            // Validate the historical transition without granting permission to repeat it.
            let applying = receipt.before == 80 && receipt.catalog.acceptsTrialReading(receipt.target)
            let restoring = receipt.target == 80 && receipt.catalog.acceptsTrialReading(receipt.before)
            guard receipt.original == 80, applying || restoring, receipt.topUpExpiresAt == nil
            else { throw LimitError.saveFailed }
        }
        if let expiry = receipt.topUpExpiresAt {
            guard receipt.target == 100, receipt.before < 100, receipt.requestID != nil,
                  expiry.timeIntervalSinceReferenceDate.isFinite, expiry > receipt.created
            else { throw LimitError.saveFailed }
        }
        snapshot = data
        return receipt
    }

    private func save(_ value: Receipt?) throws {
        try requireSnapshot()
        do {
            if let value {
                let data = try JSONEncoder().encode(value)
                try data.write(to: storeURL, options: .atomic)
                snapshot = data
            } else if snapshot != nil {
                try FileManager.default.removeItem(at: storeURL)
                snapshot = nil
            }
        } catch { throw LimitError.saveFailed }
    }

    private func reconcile(_ catalog: LimitCatalog, checkingSnapshot: Bool = false) throws -> LimitReading {
        let value = try driver.read(catalog)
        guard catalog.acceptsReading(value) else { throw LimitError.malformed }
        if checkingSnapshot { try requireSnapshot() }
        let date = Date()
        func result(_ outcome: LimitReading.Outcome, restore: Int? = nil,
                    receipt: Receipt? = nil) -> LimitReading {
            last = value
            let expiry = receipt?.topUpExpiresAt
            let owned = outcome == .applied && restore != nil && localRequestID != nil &&
                        receipt?.requestID == localRequestID
            if receipt?.requestID != localRequestID { localRequestID = nil }
            return LimitReading(systemLimit: value, restoreLimit: restore, checkedAt: date,
                                outcome: outcome, topUpExpiresAt: expiry,
                                topUpReturnLimit: expiry == nil ? nil : receipt?.before,
                                mayEndTopUpAutomatically: owned && expiry != nil,
                                mayRestoreAutomatically: owned)
        }
        guard var r = try load() else {
            if let last, last != value { return result(.outsideChange) }
            return result(.read)
        }
        try catalog.validateRecovery(from: r.catalog, original: r.original, target: r.target)
        if r.topUpExpiresAt != nil {
            // The previous limit may have a third, distinct recovery shortcut.
            try catalog.validateRecovery(from: r.catalog, original: r.before, target: r.target)
        }
        // A delayed setter may still execute after an intervening change.
        // Never infer ownership again from a coincidental match.
        if r.uncertain == true { return result(.uncertain) }
        if !r.confirmed {
            let elapsed = date.timeIntervalSince(r.created)
            guard (0..<180).contains(elapsed), value == r.before || value == r.target else {
                r.uncertain = true
                try save(r)
                return result(.uncertain)
            }
            if value == r.before { return result(.pending, receipt: r) }
        }
        if value == r.target {
            if r.target == r.original && r.topUpExpiresAt == nil {
                try save(nil)
                return result(.restored)
            }
            if !r.confirmed {
                r.confirmed = true
                try save(r)
            }
            return result(.applied, restore:r.original, receipt:r)
        }
        try save(nil)
        return result(.outsideChange)
    }

    /// Explicit manual release after unresolved write. Never issues a system command.
    public func release() throws {
        guard !busy else { throw LimitError.occupied }
        let fd = try lockJournal()
        defer { Darwin.close(fd) }
        try save(nil)
        last = nil
        active = nil
        localRequestID = nil
    }

    public func apply(_ target: Int) async throws -> LimitReading {
        guard LimitCatalog.levels.contains(target) else { throw LimitError.unsupported }
        return try await change(.apply(target))
    }
    /// This option authorizes only one command. It is never read from a journal.
    public func requestTrial(_ target: Int, allowDescent: Bool = false) async throws -> LimitReading {
        guard LimitCatalog.trialLevels.contains(target) else { throw LimitError.unsupported }
        return try await change(.trial(target, allowDescent: allowDescent))
    }
    public func requestSixty() async throws -> LimitReading {
        try await requestTrial(60)
    }

    public func restore(automatically: Bool = false) async throws -> LimitReading {
        try await change(.restore(automatically: automatically))
    }

    public func startTopUp(expiresAt: Date, requestID: UUID = UUID()) async throws -> LimitReading {
        guard expiresAt.timeIntervalSinceReferenceDate.isFinite, expiresAt > Date()
        else { throw TopUpError.expired }
        return try await change(.startTopUp(expiresAt,requestID))
    }

    /// Automatic termination is restricted to this running session's confirmed
    /// top-up. After a restart, the user can explicitly end it or restore all.
    public func endTopUp(automatically: Bool = false) async throws -> LimitReading {
        try await change(.endTopUp(automatically: automatically))
    }

    /// The live guardian holds the random ID supplied before the top-up.
    /// Never derive this capability from a receipt left on disk.
    public func returnGuardedTopUp(id:UUID, prior:Int) async throws -> LimitReading {
        try await change(.guardedReturn(id,prior))
    }

    public func connectGuardedTopUp(id:UUID,prior:Int) throws -> LimitReading {
        guard !busy else { throw LimitError.occupied }
        let fd=try lockJournal()
        defer { Darwin.close(fd) }
        guard try ownsConfirmedTopUp(id:id,prior:prior) else { throw TopUpError.manualRecovery }
        let catalog=try driver.discover()
        active=catalog
        last=nil
        return try reconcile(catalog)
    }

    public func guardOwnsTopUp(id:UUID,prior:Int) throws -> Bool {
        guard !busy else { throw LimitError.occupied }
        let fd=try lockJournal()
        defer { Darwin.close(fd) }
        return try ownsConfirmedTopUp(id:id,prior:prior)
    }

    private func ownsConfirmedTopUp(id:UUID,prior:Int) throws -> Bool {
        guard let r=try load(), r.requestID==id, r.before==prior, r.target==100,
              r.topUpExpiresAt != nil, r.uncertain != true else { return false }
        guard r.confirmed else { throw LimitError.pending }
        return true
    }

    private func change(_ action: LimitAction) async throws -> LimitReading {
        guard !busy else { throw LimitError.occupied }
        busy = true
        defer { busy = false }
        let fd = try lockJournal()
        defer { Darwin.close(fd) }
        try requireSnapshot()
        if case .guardedReturn(let id,let prior)=action {
            guard let r=try load(), r.requestID==id, r.before==prior, r.target==100,
                  r.topUpExpiresAt != nil, r.confirmed, r.uncertain != true,
                  [80,85,90,95].contains(prior) else { throw TopUpError.manualRecovery }
        }
        let catalog = try checkedCatalog()
        guard let displayed = last else { throw LimitError.stale }
        let checked = try reconcile(catalog, checkingSnapshot:true)
        guard checked.outcome != .outsideChange, checked.systemLimit == displayed else { return checked }
        guard checked.outcome != .pending && checked.outcome != .uncertain else { throw LimitError.pending }
        let target: Int
        let restoring: Bool
        var expiry: Date?
        var allowDescent = false
        if LimitCatalog.recordedTrialLevels.contains(displayed) {
            // A pre-existing low limit may be managed elsewhere. Do not claim it.
            guard case .restore = action, checked.restoreLimit != nil else { throw LimitError.conflict }
        }
        switch action {
        case let .trial(level, descent):
            guard catalog.permitsTrial(level, allowDescent: descent), checked.topUpExpiresAt == nil,
                  checked.restoreLimit == nil, displayed == 80 else { throw LimitError.lowPreflight }
            target = level
            allowDescent = descent
            restoring = false
        case let .apply(level):
            guard checked.topUpExpiresAt == nil else { throw TopUpError.active }
            target = level
            restoring = false
        case let .restore(automatically):
            guard let original = checked.restoreLimit else { throw LimitError.noRecovery }
            guard !automatically || checked.mayRestoreAutomatically else { throw LimitError.stale }
            target = original
            restoring = true
        case .guardedReturn(_,let prior):
            guard displayed==100, checked.topUpReturnLimit==prior else { throw LimitError.stale }
            target=prior
            restoring=true
        case let .startTopUp(deadline,_):
            guard checked.topUpExpiresAt == nil else { throw TopUpError.active }
            target = 100
            restoring = false
            expiry = deadline
        case let .endTopUp(automatically):
            guard let prior = checked.topUpReturnLimit else { throw LimitError.noRecovery }
            guard !automatically || checked.mayEndTopUpAutomatically else { throw TopUpError.manualRecovery }
            target = prior
            restoring = true
        }
        if target == displayed {
            // Original 100 → applied 85 → temporary 100. On full restoration
            // the original limit is already in place, but the top-up must end.
            if restoring, checked.topUpExpiresAt != nil {
                try save(nil)
                localRequestID = nil
                return LimitReading(systemLimit:displayed, restoreLimit:nil,
                                    checkedAt:checked.checkedAt, outcome:.restored,
                                    topUpExpiresAt:nil, topUpReturnLimit:nil, mayEndTopUpAutomatically:false,
                                    mayRestoreAutomatically:false)
            }
            return LimitReading(systemLimit:displayed, restoreLimit:checked.restoreLimit,
                                checkedAt:checked.checkedAt, outcome:.unchanged,
                                topUpExpiresAt:nil, topUpReturnLimit:nil, mayEndTopUpAutomatically:false,
                                mayRestoreAutomatically:checked.mayRestoreAutomatically)
        }
        let original = checked.restoreLimit ?? displayed
        try catalog.require(original)
        try catalog.require(target)
        if expiry != nil { try catalog.require(displayed) }
        try await validate(restoring)
        try Task.checkCancellation()
        let current = try reconcile(checkedCatalog(), checkingSnapshot:true)
        guard current.systemLimit == displayed, current.outcome != .outsideChange else { return current }
        guard current.outcome != .pending && current.outcome != .uncertain,
              current.restoreLimit == checked.restoreLimit,
              current.topUpReturnLimit == checked.topUpReturnLimit,
              current.topUpExpiresAt == checked.topUpExpiresAt else { throw LimitError.stale }
        try await validate(restoring)
        try Task.checkCancellation()
        let previousReceipt = try snapshot.map { try JSONDecoder().decode(Receipt.self, from: $0) }
        let created = Date()
        if let expiry, expiry <= created { throw TopUpError.expired }
        let requestID:UUID
        if case .startTopUp(_,let given)=action { requestID=given } else { requestID=UUID() }
        try save(Receipt(catalog:catalog, original:original, before:displayed,
                         target:target, created:created, confirmed:false, requestID:requestID,
                         topUpExpiresAt:expiry))
        let previousRequestID = localRequestID
        // A timeout or launch failure leaves the receipt for manual recovery.
        // A later matching value alone cannot authorize automatic restoration.
        localRequestID = nil
        do {
            if allowDescent {
                try driver.writeWithDescent(target, expecting: displayed, using: catalog)
            } else {
                try driver.write(target, expecting: displayed, using: catalog)
            }
            // Automatic restoration still requires a matching read in reconcile.
            localRequestID = requestID
        } catch let error as LimitError where error == .lowRejected || error == .lowPreflight {
            guard LimitCatalog.trialLevels.contains(target) else { throw error }
            // Rejection is only reported when the helper saw a refusal AND
            // matched the old reading. An ambiguous write keeps the journal.
            try save(previousReceipt)
            localRequestID = previousRequestID
            throw error
        } catch LimitError.stale {
            // Native preflight observed an external change and never invoked the setter.
            try save(previousReceipt)
            localRequestID = previousRequestID
            throw LimitError.stale
        }
        for attempt in 0..<retries {
            if attempt != 0 { try await Task.sleep(for: pause) }
            let state = try reconcile(checkedCatalog(), checkingSnapshot:true)
            if state.outcome != .pending || attempt == retries-1 { return state }
        }
        throw LimitError.pending
    }
}
