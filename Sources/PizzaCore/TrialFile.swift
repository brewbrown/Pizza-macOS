// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Only drives read-only reconnection. A pending or ambiguous write is never retried.
public struct ReadBackoff: Sendable {
    private var next: TimeInterval?
    private var delay: TimeInterval = 30
    public init() {}
    public mutating func schedule(uptime: TimeInterval) {
        guard uptime.isFinite && uptime >= 0 else { next = nil; return }
        next = uptime + delay
        delay = min(delay * 2, 300)
    }
    public func ready(uptime: TimeInterval) -> Bool {
        guard let next, uptime.isFinite else { return false }
        return uptime >= next
    }
}

public enum SwitchEvidence: String, CaseIterable, Sendable {
    case unknown = "미확인", steady = "전환 없음 확인", switched = "전환 관측"
    public var switching: Bool? {
        switch self {
        case .unknown: nil
        case .steady: false
        case .switched: true
        }
    }
}
extension HoldAssessment {
    public var summary: String {
        if status == .failed { return tr("유지 조건 이탈") }
        if reasons.contains("invalidTarget") { return tr("지원하지 않는 관측 목표 · 미판정") }
        if status == .consistent { return tr("이번 관측에서 \(target)% 부근 유지 확인") }
        if reasons.contains("incompleteCapture") { return tr("관측 시간 부족 · 미판정") }
        if reasons.contains("coverageBelow95Percent") { return tr("유효 관측률 95% 미만 · 미판정") }
        if reasons.contains("cumulativeCapacityDrift") { return tr("배터리 용량 변동 · 미판정") }
        if reasons.contains("adapterSwitchingUnverified") { return tr("유효 관측 확보 · 전원 전환 미확인") }
        return tr("측정값 확인 필요 · 미판정")
    }
}

/// Keep the original ISO timestamps and add a lossless wall clock to distinguish
/// two power events in the same second. Legacy ISO-only telemetry stays readable.
public enum TrialFile {
    private struct Row: Encodable {
        let sample: Sample
        let target: Int?
        enum Key: String, CodingKey { case observedReferenceSeconds, trialTarget }
        func encode(to encoder: Encoder) throws {
            try sample.encode(to:encoder)
            var c = encoder.container(keyedBy:Key.self)
            try c.encode(sample.date.timeIntervalSinceReferenceDate,forKey:.observedReferenceSeconds)
            try c.encodeIfPresent(target,forKey:.trialTarget)
        }
    }
    public static func encode(_ rows: [Sample], target: Int? = nil) throws -> Data {
        if let target, !Care.trialTargets.contains(target) { throw CocoaError(.fileWriteUnknown) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var output = Data()
        for row in rows {
            output += try encoder.encode(Row(sample:row, target:target))
            output.append(10)
        }
        return output
    }
    public static func decode(_ data: Data) throws -> [Sample] {
        try capture(data).rows
    }
    public static func capture(_ data: Data) throws -> (rows:[Sample], target:Int?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { input in
            let c = try input.singleValueContainer()
            if let seconds = try? c.decode(Double.self), seconds.isFinite {
                return Date(timeIntervalSinceReferenceDate:seconds)
            }
            let raw = try c.decode(String.self)
            if let date = try? Date(raw,strategy:.iso8601) { return date }
            return try Date(raw,strategy:.iso8601.time(includingFractionalSeconds:true))
        }
        var target: Int?
        var hasLegacyRows = false
        let rows: [Sample] = try data.split(separator:10).map { line in
            guard var fields = try JSONSerialization.jsonObject(with:Data(line)) as? [String:Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            // A capture cannot silently switch observation targets halfway through.
            if let raw = fields["trialTarget"] {
                guard !hasLegacyRows, let number = raw as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(), let value = Int(exactly:number),
                      Care.trialTargets.contains(value), target == nil || target == value else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                target = value
            } else {
                guard target == nil else { throw CocoaError(.fileReadCorruptFile) }
                hasLegacyRows = true
            }
            if let reference = fields["observedReferenceSeconds"] as? NSNumber {
                guard CFGetTypeID(reference) != CFBooleanGetTypeID(),
                      let raw = fields["date"] as? String,
                      let original = try? Date(raw,strategy:.iso8601),
                      abs(original.timeIntervalSinceReferenceDate - reference.doubleValue) < 1 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                // Preserve the exact double, including a sub-millisecond event.
                fields["date"] = reference
            }
            return try decoder.decode(Sample.self,from:JSONSerialization.data(withJSONObject:fields))
        }
        return (rows,target)
    }
}
