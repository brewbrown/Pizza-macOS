// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation

/// The helper always starts at 80%. The public snapshot contains no paths,
/// user identifiers or authority to run another low-limit request.
public struct SessionReceipt: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case pending, active, restoring, external, observing }
    public let id: UUID
    public let target: Int
    public let started: Date
    public var phase: Phase
    public var lastAutomaticAttempt: Date?
    public var protection: RecoveryScope?
    public var recoveryIssued: Bool?
    public var recoveryRefused: Bool?
    public var recoveryStarted: Date?
    public var recoveryChecks: Int?

    public init(id: UUID, target: Int, started: Date, phase: Phase) {
        self.id = id
        self.target = target
        self.started = started
        self.phase = phase
    }

    fileprivate func encoded() throws -> Data {
        guard (0...5).contains(recoveryChecks ?? 0),
              (recoveryStarted == nil) == (recoveryChecks == nil),
              (50...75).contains(target), target.isMultiple(of: 5),
              started.timeIntervalSinceReferenceDate.isFinite,
              (Date.distantPast...Date.distantFuture).contains(started) else {
            throw SessionJournal.Failure.invalid
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

public enum JournalView: Equatable, Sendable {
    case absent, invalid, record(SessionReceipt)
}

/// One writer per Mac. The UI can inspect a complete snapshot but never
/// creates the directory, takes the writer lock or repairs an invalid record.
public final class SessionJournal {
    public enum Failure: Error { case occupied, unavailable, invalid, stale }
    private static let location = PizzaPaths.sessionDirectory
    static let fileName = "session.json"
    static let lockName = "controller.lock"
    private let dir: Int32
    private let lease: Int32
    private let owner: uid_t
    private var previousLease: Int32?
    private let mutex = NSLock()

    public static func inspect() -> JournalView {
        guard Legacy036.sessionIsClear else { return .invalid }
        return inspect(directory: location, owner: 0)
    }

    static func inspect(directory: String, owner: uid_t) -> JournalView {
        let fd = openDirectory(directory)
        guard fd >= 0 else { return errno == ENOENT ? .absent : .invalid }
        defer { Darwin.close(fd) }
        return readRecord(fd, owner)
    }

    public convenience init() throws {
        guard getuid() == 0, geteuid() == 0 else { throw Failure.unavailable }
        guard Legacy036.sessionIsClear else { throw Failure.occupied }
        try self.init(directory: Self.location, owner: 0)
        previousLease = try Legacy036.reserveController(in: Legacy036.sessionDirectory, owner: 0)
        guard Legacy036.sessionIsClear else { throw Failure.occupied }
    }

    init(directory: String, owner: uid_t) throws {
        guard owner == geteuid(), !directory.utf8.contains(0) else { throw Failure.unavailable }
        let created = mkdir(directory, 0o755) == 0
        guard created || errno == EEXIST else { throw Failure.unavailable }
        let fd = Self.openDirectory(directory)
        guard fd >= 0 else { throw Failure.unavailable }
        do {
            if created {
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_uid == owner,
                      fchmod(fd, 0o755) == 0 else { throw Failure.unavailable }
            }
            guard Self.validDirectory(fd, owner) else { throw Failure.invalid }
            let flags = O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | O_CREAT | O_EXLOCK
            let lock = Darwin.openat(fd, Self.lockName, flags, mode_t(0o600))
            guard lock >= 0 else { throw errno == EWOULDBLOCK ? Failure.occupied : Failure.unavailable }
            guard Self.validFile(lock, owner, 0o600) else {
                Darwin.close(lock)
                throw Failure.invalid
            }
            self.lease = lock
            self.dir = fd
            self.owner = owner
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    deinit {
        if let previousLease { Darwin.close(previousLease) }
        Darwin.close(lease)
        Darwin.close(dir)
    }

    private static func openDirectory(_ path: String) -> Int32 {
        let restriction = (path == location || path == Legacy036.sessionDirectory) ? O_NOFOLLOW_ANY : O_NOFOLLOW
        return Darwin.open(path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | restriction)
    }

    private static func validDirectory(_ fd: Int32, _ owner: uid_t) -> Bool {
        var s = stat()
        return fstat(fd, &s) == 0 && s.st_uid == owner && s.st_mode == 0o040755 && s.st_nlink > 0
    }

    private static func validFile(_ fd: Int32, _ owner: uid_t, _ mode: mode_t) -> Bool {
        var s = stat()
        return fstat(fd, &s) == 0 && s.st_uid == owner && s.st_nlink == 1 && s.st_mode == (0o100000 | mode)
    }

    private static func readRecord(_ dir: Int32, _ owner: uid_t) -> JournalView {
        guard validDirectory(dir, owner) else { return .invalid }
        let fd = Darwin.openat(dir, fileName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .absent : .invalid }
        defer { Darwin.close(fd) }
        var s = stat()
        guard validFile(fd, owner, 0o644), fstat(fd, &s) == 0,
              s.st_size > 0, s.st_size <= 1024 else { return .invalid }
        var data = Data(count: Int(s.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        // Only accept the exact format we publish. Codable on its own ignores
        // additional fields and can silently coalesce duplicate JSON keys.
        guard count == data.count, let record = try? JSONDecoder().decode(SessionReceipt.self, from: data),
              (try? record.encoded()) == data else { return .invalid }
        return .record(record)
    }

    public func load() -> JournalView {
        var openLock = stat(), linkedLock = stat()
        guard Self.validFile(lease, owner, 0o600), fstat(lease, &openLock) == 0,
              fstatat(dir, Self.lockName, &linkedLock, AT_SYMLINK_NOFOLLOW) == 0,
              openLock.st_dev == linkedLock.st_dev, openLock.st_ino == linkedLock.st_ino else { return .invalid }
        return Self.readRecord(dir, owner)
    }

    public func replace(_ expected: SessionReceipt?, with next: SessionReceipt?) throws {
        mutex.lock()
        defer { mutex.unlock() }
        let old = expected.map(JournalView.record) ?? .absent
        guard load() == old else { throw Failure.stale }
        if let next {
            if let expected {
                guard next.id == expected.id, next.started == expected.started,
                      next.target == expected.target, next.protection == expected.protection else { throw Failure.invalid }
            }
            let data = try next.encoded()
            try publish(data,at:Self.fileName) { self.load()==old }
        } else {
            guard expected != nil else { return }
            guard unlinkat(dir, Self.fileName, 0) == 0 else { throw Failure.unavailable }
        }
        guard fsync(dir) == 0, load() == (next.map(JournalView.record) ?? .absent) else {
            throw Failure.unavailable
        }
    }

    private func publish(_ data:Data,at destination:String,validated:()->Bool) throws {
        let name = ".stage-" + UUID().uuidString
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.openat(dir, name, flags, mode_t(0o600))
        guard fd >= 0 else { throw Failure.unavailable }
        defer {
            Darwin.close(fd)
            unlinkat(dir, name, 0)
        }
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        guard count == data.count, fchmod(fd, 0o644) == 0,
              Self.validFile(fd, owner, 0o644), fsync(fd) == 0 else { throw Failure.unavailable }
        guard validated() else { throw Failure.stale }
        guard renameat(dir, name, dir, destination) == 0 else { throw Failure.unavailable }
    }

    public struct Result:Codable {
        public enum State:String,Codable { case restored, external, check }
        public let date:Date
        public let state:State
        public var message:String {
            switch state {
            case .restored: tr("도우미가 80% 복원을 확인했습니다.")
            case .external: tr("외부 한도를 유지했습니다. 현재 설정을 확인하세요.")
            case .check: tr("도우미가 80% 복원을 확인하지 못했습니다. 시스템 설정에서 확인하세요.")
            }
        }
    }

    // Last outcome is separate from the authority-bearing session. It must
    // never be used as a source of targets, credentials or recovery requests.
    public func report(_ state:Result.State) throws {
        mutex.lock()
        defer { mutex.unlock() }
        let data=try JSONEncoder().encode(Result(date:Date(),state:state))
        try publish(data,at:"last-result.json") { Self.validDirectory(self.dir,self.owner) }
        guard fsync(dir)==0 else { throw Failure.unavailable }
    }

    public static func lastResult() -> Result? { lastResult(directory:location,owner:0) }
    static func lastResult(directory:String,owner:uid_t) -> Result? {
        let dir=openDirectory(directory)
        guard dir>=0 else { return nil }
        defer { Darwin.close(dir) }
        guard validDirectory(dir,owner) else { return nil }
        let fd=Darwin.openat(dir,"last-result.json",O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd>=0 else { return nil }
        defer { Darwin.close(fd) }
        var s=stat()
        guard validFile(fd,owner,0o644), fstat(fd,&s)==0, s.st_size>0, s.st_size<512 else { return nil }
        var data=Data(count:Int(s.st_size))
        let count=data.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress!,$0.count) }
        guard count==data.count else { return nil }
        return try? JSONDecoder().decode(Result.self,from:data)
    }
}
