// SPDX-License-Identifier: MPL-2.0
import PizzaSignals
import Foundation

public enum MenuPolicy {
    public static func interval(visible:Bool, stable:Bool, sleeping:Bool) -> TimeInterval? {
        if sleeping { return nil }
        return visible ? 5 : stable ? 300 : 30
    }
    public static func canResume(_ percent:Int, target:Int = 50) -> Bool {
        LimitCatalog.trialLevels.contains(target) && percent >= 20 && percent <= target
    }
}

public struct UnpluggedAlert {
    private var notified = false
    private var lastTarget:Int?
    public init() {}
    public mutating func check(percent:Int, target:Int, connected:Bool, enabled:Bool) -> Bool {
        if lastTarget != target || connected || !enabled || percent > target+2 { notified=false }
        lastTarget=target
        guard enabled, !connected, !notified, (20...90).contains(target), (0...target).contains(percent) else { return false }
        notified=true
        return true
    }
}

public enum PizzaAction:Int32, Sendable {
    case apply = 1, restore, resume, probe, safetyRestore
    public static func decide(armed:Bool, active:Bool, plugged:Bool, percent:Int,
                              manual:Int?, registration:PowerRegistration, blocked:Bool, target:Int = 50) -> PizzaAction? {
        guard LimitCatalog.trialLevels.contains(target), !blocked, plugged, manual==80, registration == .limit(80) else { return nil }
        if active { return MenuPolicy.canResume(percent,target:target) ? .resume : nil }
        return armed && (20...80).contains(percent) ? .apply : nil
    }
    // Each new opcode includes its exact target. An older helper rejects these bytes.
    public func encode(target:Int) -> UInt8? {
        if self == .probe { return 4 }
        guard LimitCatalog.trialLevels.contains(target) else { return nil }
        return UInt8((Int(rawValue) * 10) + (target - 50) / 5)
    }
    public static func decode(_ byte:UInt8) -> (action:PizzaAction,target:Int)? {
        if byte == 4 { return (.probe,0) }
        guard let action=PizzaAction(rawValue:Int32(byte/10)), action != .probe else { return nil }
        let target=50+Int(byte%10)*5
        guard LimitCatalog.trialLevels.contains(target) else { return nil }
        return (action,target)
    }
    public func send(target:Int, session:UUID? = nil) -> Int32 {
        guard let byte=encode(target:target) else { return 0 }
        if self == .apply || self == .probe { return PizzaControlRequest(Int32(byte), nil) }
        guard var value=session?.uuid else { return 0 }
        return withUnsafeBytes(of:&value) {
            PizzaControlRequest(Int32(byte), $0.bindMemory(to:UInt8.self).baseAddress)
        }
    }
}
