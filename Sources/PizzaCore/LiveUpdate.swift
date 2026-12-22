// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import PizzaSignals

/// Only the administrator-approved installer stages clients. The daemon
/// commits a verified client without changing its own executable or session.
public struct UpdateTicket: Equatable, Sendable {
    public let base: String
    public let prior: String
    public let next: String
    public let session: UUID
    public let build: Int
    public static let directory = PizzaPaths.sessionDirectory + "/"
    public static let active = directory + "client.active"
    public static let pending = directory + "client.pending"

    public init?(_ text: String) {
        let v = text.split(separator:" ",omittingEmptySubsequences:false).map(String.init)
        guard v.count == 5, v.prefix(3).allSatisfy({ key in
            key.utf8.count == 40 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }), v[2] != v[1], v[2] != v[0], let id = UUID(uuidString:v[3]),
        let n = Int(v[4]), n > 0, String(n) == v[4] else { return nil }
        base=v[0]; prior=v[1]; next=v[2]; session=id; build=n
    }

    public var text:String { "\(base) \(prior) \(next) \(session.uuidString) \(build)" }

    public static func read(_ path:String) -> Self? {
        guard path == active || path == pending else { return nil }
        var info = stat()
        guard lstat(directory,&info)==0, info.st_uid==0, info.st_mode & 0o022 == 0,
              info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fstat(fd,&info)==0, info.st_uid==0, info.st_mode & 0o022 == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink==1, (1...256).contains(info.st_size) else { return nil }
        var bytes=[UInt8](repeating:0,count:Int(info.st_size))
        guard Darwin.read(fd,&bytes,bytes.count)==info.st_size else { return nil }
        return Self(String(decoding:bytes,as:UTF8.self))
    }

    public func matches(base:String, current:String, build:Int, receipt:SessionReceipt) -> Bool {
        self.base == base && self.prior == current && self.build > build &&
        receipt.id == session && receipt.phase == .observing && receipt.recoveryIssued != true &&
        receipt.protection?.revision == ChargePlatform.revision &&
        LimitCatalog.trialLevels.contains(receipt.target)
    }
}

public enum UpdateRequest: Int32 {
    case offer = 60, claim = 61, cancel = 62
    public func send(_ session:UUID) -> Int32 {
        var value=session.uuid
        return withUnsafeBytes(of:&value) {
            PizzaControlRequest(rawValue,$0.bindMemory(to:UInt8.self).baseAddress)
        }
    }
}

public struct UpdateOffer: Sendable {
    public let ticket:UpdateTicket
    private let start:TimeInterval
    private let date:Date
    public init(_ ticket:UpdateTicket, uptime:TimeInterval, date:Date) {
        self.ticket=ticket; start=uptime; self.date=date
    }
    public func valid(_ incoming:UpdateTicket?, uptime:TimeInterval, date:Date) -> Bool {
        let elapsed=uptime-start
        return incoming == ticket && (0..<30).contains(elapsed) &&
            (0..<30).contains(date.timeIntervalSince(self.date)) &&
            abs(date.timeIntervalSince(self.date)-elapsed) <= 2
    }
}
