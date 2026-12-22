// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A forecast only. The package has no driver that applies these decisions.
public enum Forecast: String, Sendable {
    case battery, invalid, systemManaged, unsupported, cooling, noTemperature, hold, refill, atLimit, aboveLimit
}

public struct Plan: Equatable, Sendable {
    public let limit: Int
    public let band: Int
    public let heatThreshold: Double?
    public let simulateLowLimit: Bool
    public init(limit: Int = 80, band: Int = 5, heatThreshold: Double? = nil, simulateLowLimit: Bool = false) {
        self.limit = limit
        self.band = band
        self.heatThreshold = heatThreshold
        self.simulateLowLimit = simulateLowLimit
    }
}

public struct Policy: Sendable {
    private var filling = false
    private var coolUntil: TimeInterval?
    private var previousPlan: Plan?
    private var lastTime: TimeInterval?
    public init() {}

    public mutating func predict(percent: Int, onAC: Bool, temperatureC: Double?,
                                 time: TimeInterval, plan: Plan = Plan(), systemOverride: Bool = false) -> Forecast {
        guard time.isFinite, time >= 0, (0...100).contains(percent),
              (20...100).contains(plan.limit), (0...20).contains(plan.band),
              plan.limit - plan.band >= 20,
              plan.heatThreshold.map({ (20...45).contains($0) }) ?? true else {
            self = Policy()
            return .invalid
        }
        if let lastTime, time < lastTime { self = Policy(); return .invalid }
        lastTime = time
        if previousPlan != plan { filling = false }
        previousPlan = plan
        if !onAC { filling = false; return .battery }
        if systemOverride { filling = false; return .systemManaged }
        if plan.limit < 80 && !plan.simulateLowLimit { filling = false; return .unsupported }
        if percent >= plan.limit { filling = false }
        if let threshold = plan.heatThreshold {
            guard let t = temperatureC, (-20...100).contains(t) else { return .noTemperature }
            if let until = coolUntil, time < until { return .cooling }
            if t >= threshold { coolUntil = time + 300; return .cooling }
            coolUntil = nil
        }
        if percent > plan.limit { return .aboveLimit }
        if percent == plan.limit { return .atLimit }
        if percent <= plan.limit - plan.band { filling = true }
        return filling ? .refill : .hold
    }
}
