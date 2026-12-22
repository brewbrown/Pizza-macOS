// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Only present fresh and consistent power samples. Never impute input from
/// the adapter rating, or battery power from the difference of two sensors.
public struct PowerReadout: Sendable {
    public let sample: Sample?
    public let flow: DeskFlow
    public let temperatureValue: Double?
    public let temperatureLabel: String
    public init(_ row: Sample?, now:Date, conflict:Bool) {
        flow = DeskFlow.read(row, now:now, conflict:conflict)
        sample = flow == .conflict || flow == .missing ? nil : row
        // A power-source disagreement does not invalidate the temperature
        // sensor. Reject invalid times and stale observations independently.
        temperatureLabel = row?.temperatureIsEstimate == true ? tr("배터리 온도 추정") : tr("배터리 온도")
        if let row, let t = row.temperatureC, t.isFinite, (-20...100).contains(t),
           let stamp = row.registryUpdatedAt, stamp.timeIntervalSince1970 > 0,
           (0...180).contains(now.timeIntervalSince(row.date)),
           row.registryIsFresh(at:row.date), row.registryIsFresh(at:now) {
            temperatureValue = t
        } else {
            temperatureValue = nil
        }
    }
    public var input:Double? {
        guard sample?.externalConnected == true else { return nil }
        return sample?.inputWatts.flatMap { (0...500).contains($0) ? $0 : nil }
    }
    public var load:Double? { sample?.systemLoadWatts.flatMap { (0...500).contains($0) ? $0 : nil } }
    public var battery:Double? {
        guard let i = sample?.milliamps, let w = sample?.batteryWatts,
              (-500...500).contains(w), (w == 0 && i == 0) || (w > 0 && i > 0) || (w < 0 && i < 0)
        else { return nil }
        return w
    }
    public var temperature:String { temperatureValue.map { String(format:"%.1f°C",$0) } ?? "—" }
    public var percent:String { sample.map { "\($0.percent)%" } ?? "—" }
    // Physical connection and instantaneous battery current are independent.
    public var connectionLabel: String {
        guard let row = sample else { return tr("전원 미확인") }
        if row.externalConnected == true { return tr("어댑터 연결") }
        return row.onAC ? tr("전원 미확인") : tr("배터리 전원")
    }

    public func trialObservation(target: Int, saved: Int?, registration: PowerRegistration,
                                 full: FullRequest) -> String {
        if full == .requested { return tr("macOS 일시 완충 요청 감지") }
        guard full == .notObserved else { return tr("일시 완충 상태 확인 중") }
        if registration == .ambiguous { return tr("여러 충전 정책 감지 · 설정 확인 필요") }
        guard saved == target && registration == .limit(target) else {
            return tr("\(target)% 저장값과 전원 서비스 등록 확인 중")
        }
        let prefix = tr("\(target)% 등록 확인")
        guard let s = sample, let current = s.milliamps, let range = Care.trialRange(for:target) else {
            return prefix + tr(" · 센서 확인 중")
        }
        if !s.onAC || s.externalConnected != true { return prefix + tr(" · 전원 연결 확인 필요") }
        if s.percent > range.upperBound {
            if current < 0 {
                return prefix + tr(" · 방전 중 · 잔량 \(range.lowerBound)~\(range.upperBound)%에서 70분 관측 시작")
            }
            return prefix + (current == 0 && !s.charging ? tr(" · 전류 0 mA · 잔량 변화 대기") : tr(" · 충전 상태 확인 중"))
        }
        if s.percent < range.lowerBound { return prefix + tr(" · 관측 범위 아래") }
        return prefix + tr(" · 관측 범위 진입 · ") + (current == 0 && !s.charging ? tr("전류 0 mA") : mode)
    }

    public var mode:String {
        switch flow {
        case .idle: tr("충전 안 함")
        case .charging: tr("충전 중")
        case .full: tr("완충")
        case .battery, .attached: tr("배터리 사용 중")
        case .current: (sample?.milliamps ?? 0) < 0 ? tr("방전 전류 감지") : tr("전류 감지 · 충전 미확인")
        case .noCurrentInfo: tr("충전 안 함 · 전류 미확인")
        case .missing, .conflict: PizzaLanguage.current.label(flow.rawValue)
        }
    }
    public static func watts(_ value:Double?, signed:Bool=false) -> String {
        guard let value, value.isFinite else { return "—" }
        let sign = value < 0 ? "−" : signed && value > 0 ? "+" : ""
        if value != 0 && abs(value) < 0.05 {
            return sign + String(format:"%.0f mW",abs(value)*1000)
        }
        return sign + String(format:"%.1f W",abs(value))
    }
    public func menu(_ fields:Set<String>) -> String {
        var parts:[String] = []
        if fields.contains("percent") { parts.append(percent) }
        for (key,label,val) in [("input",tr("입"),input),("load",tr("맥"),load),("battery",tr("배"),battery)] where fields.contains(key) {
            parts.append(label + Self.watts(val,signed:key == "battery").replacingOccurrences(of:" ",with:""))
        }
        if fields.contains("temp") { parts.append(temperatureValue == nil ? "—°C" : temperature) }
        if fields.contains("state") { parts.append(mode) }
        return parts.joined(separator:"  ")
    }
}
