// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin

public enum LimitError: Error, LocalizedError, Equatable, Sendable {
    case lowRejected, lowPreflight, service, timedOut, missing(String), ambiguous, changed, malformed, unsupported, occupied
    case systemFull, conflict, unavailable, pending, noRecovery, stale, denied, saveFailed
    public var errorDescription: String? {
        switch self {
        #if PIZZA_NATIVE
        case .service: tr("이 Mac에서 직접 한도 조회를 사용할 수 없습니다. 배터리 설정을 확인하세요.")
        case .timedOut: tr("응답이 늦습니다. 변경을 반복하지 말고 한도를 다시 조회하세요.")
        case .missing, .ambiguous, .changed: tr("지원 한도나 제어 방식이 바뀌었습니다. 이전 빌드의 복구 기록도 확인하세요.")
        case .malformed: tr("macOS가 반환한 수동 충전 한도를 확인할 수 없습니다.")
        case .denied: tr("macOS에서 설정 성공을 확인하지 못했습니다. 수동 한도를 다시 조회하세요.")
        #else
        case .service: tr("단축어에 연결하지 못했습니다. 단축어 앱과 실행 권한을 확인하세요.")
        case .timedOut: tr("단축어 응답이 늦습니다. 다시 요청하기 전에 한도를 조회하세요.")
        case .missing(let name): tr("‘\(name)’ 단축어가 필요합니다.")
        case .ambiguous: tr("같은 이름의 단축어가 여러 개 있습니다.")
        case .changed: tr("단축어가 바뀌었습니다. 내용을 확인하고 다시 연결하세요.")
        case .malformed: tr("한도를 읽지 못했습니다. ‘배터리 상태 가져오기’의 ‘충전 한도’를 선택하세요.")
        case .denied: tr("단축어 실행에 실패했습니다. 설정과 권한을 확인하세요.")
        #endif
        case .systemFull: tr("macOS의 일시 완충 요청을 감지해 새 한도 적용을 보류합니다.")
        case .lowRejected: tr("macOS가 실험 한도를 거절했습니다. 기존 한도를 유지합니다.")
        case .lowPreflight: tr("실험 조건이 달라져 설정을 변경하지 않았습니다.")
        case .unsupported: tr("이 환경에서 해당 충전 한도를 사용할 수 없습니다.")
        case .occupied: tr("한도 확인이 진행 중입니다.")
        case .conflict: tr("다른 충전 관리 앱이 실행 중입니다. Pizza의 변경을 보류합니다.")
        case .unavailable: tr("외부 전원과 최신 배터리 측정값이 필요합니다.")
        case .pending: tr("이전 요청의 반영 여부를 확인하고 있습니다. 추가 변경을 보류합니다.")
        case .noRecovery: tr("Pizza가 복원할 한도가 없습니다.")
        case .stale: tr("시스템 한도가 바뀌어 변경을 취소했습니다. 다시 조회하세요.")
        case .saveFailed: tr("복구 정보를 저장할 수 없어 제어를 중단합니다.")
        }
    }
}

public struct LimitCatalog: Sendable, Equatable, Codable {
    public static let levels = [80,85,90,95,100]
    /// New experiments always start at a manual limit of 80.
    public static let trialLevels = [50,55,60,65,70,75]
    /// Version 0.6 allowed two more levels. Read, observe and restore those only.
    static let recordedTrialLevels = [40,45] + trialLevels
    private static let currentPrefix = "Pizza Limit "
    private static let legacyPrefix = Legacy036.shortcutPrefix
    // Recovery receipts keep their original shortcut names and UUIDs.
    public var shortcutPrefix: String { Self.currentPrefix }
    private var storedPrefix: String {
        entries[Self.legacyPrefix + "Get"] != nil ? Self.legacyPrefix : Self.currentPrefix
    }
    let entries: [String:UUID]
    // nil preserves recovery records of the original Shortcuts-only build.
    let nativeLevels: [Int]?
    private let allowsTrial: Bool?
    // nil is the original 60-only helper or a legacy receipt.
    private let trialRange: Bool?
    public var canRequestTrial: Bool { nativeLevels?.contains(80) == true && allowsTrial == true }
    func permitsTrial(_ n: Int, allowDescent: Bool = false) -> Bool {
        canRequestTrial && Self.trialLevels.contains(n) &&
            (trialRange == true || (n == 60 && !allowDescent))
    }
    func acceptsTrialReading(_ n: Int) -> Bool {
        nativeLevels != nil && allowsTrial == true && Self.recordedTrialLevels.contains(n) &&
            (trialRange == true || n == 60)
    }
    func acceptsReading(_ n: Int) -> Bool {
        if let nativeLevels {
            return (Self.levels.contains(n) && nativeLevels.contains(n)) || acceptsTrialReading(n)
        }
        return Self.levels.contains(n)
    }
    /// Keep the full native list for capability comparisons, but only present standard limits here.
    public var available: [Int] {
        if let nativeLevels { return nativeLevels.filter { Self.levels.contains($0) } }
        return Self.levels.filter { entries[storedPrefix + String($0)] != nil }
    }
    public init(native levels: [Int], experimental: Bool = false, supportsRange: Bool = true) throws {
        guard !levels.isEmpty, levels.allSatisfy({
            Self.levels.contains($0) || (experimental && Self.recordedTrialLevels.contains($0) && (supportsRange || $0 == 60))
        }), Set(levels).count == levels.count
        else { throw LimitError.malformed }
        entries = [:]
        nativeLevels = levels.sorted()
        allowsTrial = experimental ? true : nil
        trialRange = experimental && supportsRange ? true : nil
    }
    func require(_ level: Int) throws {
        if nativeLevels != nil {
            guard acceptsReading(level) else { throw LimitError.unsupported }
        } else { _ = try identifier(for: level) }
    }
    func validateRecovery(from saved: Self, original: Int, target: Int) throws {
        guard nativeLevels == saved.nativeLevels else { throw LimitError.changed }
        if nativeLevels != nil {
            try require(original)
            try require(target)
        } else {
            for level in [nil, Optional(original), Optional(target)] {
                guard try identifier(for: level) == saved.identifier(for: level) else { throw LimitError.changed }
            }
        }
    }
    public init(list: String) throws {
        var result = [String:UUID]()
        let actions = Set(["Get"] + Self.levels.map(String.init))
        var selectedPrefix: String?
        for line in list.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard let prefix = [Self.currentPrefix, Self.legacyPrefix].first(where: { line.hasPrefix($0) }) else { continue }
            guard let split = line.range(of: " (", options: .backwards), line.last == ")" else {
                throw LimitError.malformed
            }
            let key = String(line[..<split.lowerBound])
            guard actions.contains(String(key.dropFirst(prefix.count))) else { continue }
            // Never pair a getter from one set with a setter from the other.
            guard selectedPrefix == nil || selectedPrefix == prefix else { throw LimitError.ambiguous }
            selectedPrefix = prefix
            guard let id = UUID(uuidString: String(line[split.upperBound...].dropLast())) else { throw LimitError.malformed }
            guard result[key] == nil, !result.values.contains(id) else { throw LimitError.ambiguous }
            result[key] = id
        }
        let getter = Self.currentPrefix + "Get"
        guard result[getter] != nil else { throw LimitError.missing(getter) }
        entries = result
        nativeLevels = nil
        allowsTrial = nil
        trialRange = nil
    }

    func identifier(for level: Int?) throws -> UUID {
        if let level, !Self.levels.contains(level) { throw LimitError.unsupported }
        let key = storedPrefix + (level.map(String.init) ?? "Get")
        guard let id = entries[key] else { throw LimitError.missing(key) }
        return id
    }
    static func parse(_ output: String) throws -> Int {
        let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
        for n in levels where ["\(n)", "\(n)%", "\(n) %", "\(n).0"].contains(raw) { return n }
        throw LimitError.malformed
    }
}

public typealias ShortcutCatalog = LimitCatalog

public protocol LimitDriver: Sendable {
    func discover() throws -> LimitCatalog
    func read(_ catalog: LimitCatalog) throws -> Int
    func write(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws
    func writeWithDescent(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws
}

public extension LimitDriver {
    // Older drivers must never turn a descent request into an ordinary setter.
    func writeWithDescent(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws {
        throw LimitError.lowPreflight
    }
}

#if PIZZA_NATIVE
public typealias DefaultLimitDriver = NativeDriver
#else
public typealias DefaultLimitDriver = ShortcutDriver
public struct ShortcutDriver: LimitDriver {
    private let executable: URL
    private let timeout: TimeInterval
    public init() {
        executable = URL(fileURLWithPath: "/usr/bin/shortcuts")
        timeout = 15
    }
    init(testExecutable: URL, timeout: TimeInterval) {
        executable = testExecutable
        self.timeout = timeout
    }

    public func discover() throws -> LimitCatalog {
        try LimitCatalog(list: run(["list", "--show-identifiers"]))
    }
    public func read(_ catalog: LimitCatalog) throws -> Int {
        let id = try catalog.identifier(for: nil)
        return try LimitCatalog.parse(run(["run", id.uuidString, "--output-type", "public.plain-text"]))
    }
    public func write(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws {
        try catalog.require(expecting)
        try write(level, using: catalog)
    }
    public func write(_ level: Int, using catalog: LimitCatalog) throws {
        let id = try catalog.identifier(for: level)
        _ = try run(["run",id.uuidString])
    }

    private func run(_ args: [String]) throws -> String {
        try LimitProcess(executable: executable, timeout: timeout).run(args)
    }
}
#endif

struct LimitProcess: Sendable {
    let executable: URL
    let timeout: TimeInterval

    // Invoked off the main actor. Never persist the shortcut inventory or stderr.
    func run(_ args: [String]) throws -> String {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = executable
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        let stream = pipe.fileHandleForReading
        let fd = stream.fileDescriptor
        guard fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else { throw LimitError.service }
        do { try task.run() } catch { throw LimitError.service }
        defer {
            if task.isRunning { task.terminate() }
            try? stream.close()
        }
        let clock = ContinuousClock()
        let start = clock.now
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            guard clock.now - start < .seconds(timeout) else { throw LimitError.timedOut }
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                guard data.count + count < 2_000_000 else { throw LimitError.malformed }
                data.append(contentsOf: bytes.prefix(count))
            } else if count == 0 && !task.isRunning {
                break
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                throw LimitError.service
            } else {
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
        guard task.terminationReason == .exit && task.terminationStatus == 0 else {
            let changing = args.first == "set" || args.first == "trial-descent"
            if changing, task.terminationReason == .exit, args.count == 3, args[1] == "80",
               let n = Int(args[2]), LimitCatalog.trialLevels.contains(n) {
                if task.terminationStatus == 8 { throw LimitError.lowRejected }
                if task.terminationStatus == 9 { throw LimitError.lowPreflight }
            }
            if changing && task.terminationReason == .exit && task.terminationStatus == 5 {
                throw LimitError.stale
            }
            throw args.first == "list" || args.first == "read" ? LimitError.service : LimitError.denied
        }
        guard let output = String(data: data, encoding: .utf8) else { throw LimitError.malformed }
        return output
    }
}
