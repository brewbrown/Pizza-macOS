// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import IOKit
import CryptoKit

/// Capability checks are read-only. A new OS/firmware pair must be reviewed before enabling writes.
public enum ChargePlatform {
    // Helper protocol, independent of compatible app-only releases.
    public static let revision = 48
    public static let build = sysString("kern.osversion")
    public static let firmware: String? = {
        let node = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
        guard node != 0 else { return nil }
        defer { IOObjectRelease(node) }
        let property = IORegistryEntryCreateCFProperty(node, "system-firmware-version" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        if let s = property as? String { return s }
        guard let bytes = property as? Data else { return nil }
        return String(data: bytes.prefix(while: { $0 != 0 }), encoding: .utf8)
    }()
    public static let requiredBuild = "26C62"
    public static let requiredFirmware = "mBoot-20457.61.4"
    public static func accepts(build:String?, firmware:String?) -> Bool {
        build == requiredBuild && firmware == requiredFirmware
    }
    public static var compatible: Bool {
        #if arch(arm64)
        return accepts(build:build, firmware:firmware)
        #else
        return false
        #endif
    }
    private static func sysString(_ key:String) -> String? {
        var buf = [CChar](repeating: 0, count: 256), n = buf.count
        guard sysctlbyname(key, &buf, &n, nil, 0) == 0, n > 1, n <= buf.count, buf[n-1] == 0 else { return nil }
        return String(decoding: buf.prefix(n-1).map { UInt8(bitPattern:$0) }, as: UTF8.self)
    }
    // A per-process fallback can only shorten a resume lease. A restarted
    // supervisor treats every surviving session as orphaned, even on the same boot.
    public static let boot: UUID? = sysString("kern.bootsessionuuid").flatMap(UUID.init(uuidString:)) ?? UUID()
}

/// A public receipt must not contain the account ID, boot UUID, PID or a reusable authorization.
public struct RecoveryScope: Codable, Sendable, Equatable {
    public let revision: Int
    public let build, firmware, owner, boot: String
    private let salt: UUID
    private static func digest(_ text:String, _ salt:UUID) -> String {
        Data(SHA256.hash(data:Data((salt.uuidString + text).utf8))).base64EncodedString()
    }
    public init(build:String, firmware:String, user:uid_t, bootID:UUID) {
        let key=UUID()
        revision=ChargePlatform.revision; self.build=build; self.firmware=firmware; salt=key
        owner=Self.digest(String(user),key); boot=Self.digest(bootID.uuidString,key)
    }
    public func permits(build:String?, firmware:String?, user:uid_t) -> Bool {
        user != 0 && owner == Self.digest(String(user),salt) && revision == ChargePlatform.revision &&
        self.build == build && self.firmware == firmware && ChargePlatform.accepts(build:build,firmware:firmware)
    }
    public func sameBoot(_ id:UUID?) -> Bool {
        guard let id else { return false }
        return boot == Self.digest(id.uuidString,salt)
    }
}

/// No automatic writes on a partial readback. If a write might have reached macOS,
/// the durable marker allows subsequent reads, never another blind write.
public enum OrphanDecision: Equatable, Sendable {
    case verifyOnly, external, complete, restore
    public static func decide(_ r:SessionReceipt, _ x:SessionInput, authorized:Bool) -> Self {
        guard authorized, r.protection != nil, r.phase != .external else { return .verifyOnly }
        if x.value == 80 && x.registration == .limit(80) { return .complete }
        if let n=x.value, n != r.target && n != 80 { return .external }
        if case .limit(let n)=x.registration, n != r.target && n != 80 { return .external }
        if x.registration == .ambiguous { return .external }
        guard r.recoveryIssued != true, x.value == r.target, x.registration == .limit(r.target),
              x.blocked(target:r.target, descent:false, starting:false) == nil else { return .verifyOnly }
        return .restore
    }
}

/// Serialized by the existing system journal's exclusive writer lock.
public enum OrphanRecovery {
    public static func step(_ port:any SessionPort, expectedID:UUID, now:Date=Date(),
                            authorized:(RecoveryScope)->Bool) -> SessionResult {
        guard case .record(var r)=port.load(), r.id == expectedID,
              let scope=r.protection, r.phase != .external else { return .denied }
        do {
            let original=r
            let start=r.recoveryStarted ?? now
            let count=r.recoveryChecks ?? 0
            // A service restart cannot reset a spent budget. Still permit
            // read-only confirmation of an external change or a late success.
            let canWrite=count<5 && (0...300).contains(now.timeIntervalSince(start))
            r.phase = .restoring
            r.recoveryStarted=start
            r.recoveryChecks=min(count+1,5)
            if r != original { try port.replace(original,with:r) }
            func check() -> OrphanDecision {
                let sample=port.read()
                return .decide(r,sample,authorized:authorized(scope))
            }
            func finish(_ decision:OrphanDecision) throws -> SessionResult {
                switch decision {
                case .complete:
                    try port.replace(r,with:nil)
                    return port.load() == .absent ? .restored : .uncertain
                case .external:
                    var next=r; next.phase = .external
                    try port.replace(r,with:next)
                    return .external
                default:return .restoring
                }
            }
            let first=check()
            guard first == .restore else { return try finish(first) }
            guard canWrite else { return .restoring }
            var intent=r; intent.recoveryIssued=true
            try port.replace(r,with:intent)
            // Keep r as the preflight snapshot. A crash after this point is ambiguous.
            let final=check()
            guard port.load() == .record(intent) else { return .uncertain }
            guard final == .restore else {
                try port.replace(intent,with:r)
                return try finish(final)
            }
            let status=port.change(r.target,to:80)
            if status == 0 && r.recoveryRefused != true {
                r.recoveryRefused=true
                try port.replace(intent,with:r)
            } else { r=intent }
            return try finish(check())
        } catch { return .uncertain }
    }
}
