// SPDX-License-Identifier: MPL-2.0
import Foundation
import IOKit
import IOKit.ps

public enum TemperatureIssue: String, Codable, Sendable {
    case packUnavailable, missing, invalid, disagreement
}

public struct Sample: Codable, Sendable {
    public let date: Date
    public let percent: Int
    public let onAC: Bool
    public let charging: Bool
    public let temperatureC: Double?
    public let cycles: Int?
    public let millivolts: Int?
    public let milliamps: Int?
    public let externalConnected: Bool?
    public let rawCurrent: Int?
    public let rawMax: Int?
    /// Timestamp on AppleSmartBattery, not the individual pack sensor's sample time.
    public let registryUpdatedAt: Date?
    /// Absent in older captures and whenever the thermal reading is ambiguous.
    public let temperatureSource: String?
    /// First failed read, including transient failures recovered in the same cycle.
    public internal(set) var temperatureIssue: TemperatureIssue? = nil
    /// Registry level for both capacity counts. Older captures have no provenance.
    public internal(set) var rawCapacitySource: String? = nil
    /// The negotiated adapter rating is independent of the sampled power draw.
    public internal(set) var adapterWatts: Int? = nil
    public internal(set) var systemLoadWatts: Double? = nil
    public internal(set) var inputWatts: Double? = nil
    /// Terminal voltage × signed current. The sign alone does not establish direction.
    public internal(set) var batteryWatts: Double? = nil
    /// Requires a completion flag and full capacity. IOPS "Is Charged" alone
    /// can also describe a plugged-in battery that is only at 95%.
    public internal(set) var fullyCharged: Bool? = nil
    public var temperatureIsEstimate: Bool {
        temperatureSource?.hasPrefix("AppleSmartBatteryPack.") == true
    }
    public func registryAge(at now: Date) -> TimeInterval? {
        guard let updated = registryUpdatedAt else { return nil }
        let age = now.timeIntervalSince(updated)
        guard age.isFinite, age >= 0 else { return nil }
        return age
    }
    public func registryIsFresh(at now: Date, maxAge: TimeInterval = 180) -> Bool {
        guard maxAge.isFinite, let age = registryAge(at: now) else { return false }
        return age <= maxAge
    }
    public var rawRatioPercent: Double? {
        guard let rawCurrent, let rawMax, rawMax > 0, (0...rawMax).contains(rawCurrent) else { return nil }
        return 100 * Double(rawCurrent) / Double(rawMax)
    }

    /// A conflict calls for more samples. Lack of a conflict is not positive
    /// evidence of a charge, discharge or idle state.
    public func conflicts(with earlier: Sample) -> Bool {
        guard (0...180).contains(date.timeIntervalSince(earlier.date)),
              registryIsFresh(at: date), earlier.registryIsFresh(at: earlier.date),
              let now = registryUpdatedAt, let then = earlier.registryUpdatedAt,
              now.timeIntervalSince(then) <= 180 else { return false }
        if now < then { return true }
        let comparable = rawCapacitySource != nil && rawCapacitySource == earlier.rawCapacitySource
        func changed<T: Equatable>(_ a: T?, _ b: T?) -> Bool {
            guard let a, let b else { return false }
            return a != b
        }
        if now == then {
            return charging != earlier.charging || onAC != earlier.onAC ||
                percent != earlier.percent || changed(externalConnected, earlier.externalConnected) ||
                changed(milliamps, earlier.milliamps) || (comparable &&
                (changed(rawCurrent, earlier.rawCurrent) || changed(rawMax, earlier.rawMax)))
        }
        // A change of power source or charge phase splits a trend.
        guard onAC == earlier.onAC, charging == earlier.charging,
              !changed(externalConnected, earlier.externalConnected) else { return false }
        var rising = percent > earlier.percent
        var falling = percent < earlier.percent
        if comparable, rawMax == earlier.rawMax, rawRatioPercent != nil,
           earlier.rawRatioPercent != nil, let count = rawCurrent, let old = earlier.rawCurrent {
            rising = rising || count > old
            falling = falling || count < old
        }
        if rising && falling { return true }
        if rising { return !charging || !onAC || milliamps.map { $0 <= 0 } == true }
        if falling { return charging || milliamps.map { $0 >= 0 } == true }
        return false
    }
}

public enum Reader {
    public static func read() -> Sample? {
        retryMissingTemperature(readOnce)
    }

    // Never splice a different battery epoch into the first reading. Control
    // decisions continue to use the independent strict singleBattery path.
    static func retryMissingTemperature(_ read: () -> Sample?) -> Sample? {
        guard let first = read() else { return nil }
        guard first.temperatureC == nil, var next = read(), next.temperatureC != nil,
              next.registryIsFresh(at: next.date), next.date >= first.date,
              next.registryUpdatedAt == first.registryUpdatedAt, !next.conflicts(with: first),
              next.percent == first.percent, next.onAC == first.onAC,
              next.charging == first.charging, next.milliamps == first.milliamps,
              next.externalConnected == first.externalConnected else { return first }
        next.temperatureIssue = first.temperatureIssue
        return next
    }

    private static func readOnce() -> Sample? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for handle in list {
            guard let d = IOPSGetPowerSourceDescription(blob, handle)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  d[kIOPSIsPresentKey] as? Bool != false else { continue }
            return decode(d, extras: extras(), at: Date())
        }
        return nil
    }

    /// Strict control input. Keep the display reader tolerant of older hardware.
    /// The pack sensor has no independent timestamp. Its value remains an estimate.
    public static func singleBattery() -> Sample? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let service = IOIteratorNext(iterator)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let second = IOIteratorNext(iterator)
        if second != 0 { IOObjectRelease(second); return nil }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }

        // Current, voltage, charge flags and capacity must come from one registry epoch.
        var raw: Unmanaged<CFMutableDictionary>?
        let status = IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0)
        guard let fields = raw?.takeRetainedValue() as? [String: Any], status == KERN_SUCCESS,
              let pack = singlePack(service),
              let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        var sources = [[String: Any]]()
        for handle in list {
            guard let source = IOPSGetPowerSourceDescription(blob, handle)?.takeUnretainedValue()
                as? [String: Any] else { return nil }
            sources.append(source)
        }
        // Both the pack and IOPS descriptions are fetched separately from the service.
        // Discard the sample if the parent updated between those calls.
        let end = IORegistryEntryCreateCFProperty(service, "UpdateTime" as CFString,
                                                   kCFAllocatorDefault, 0)?.takeRetainedValue()
        return coherentSample(sources, registry: fields, pack: pack, endUpdate: end, at: Date())
    }

    static func coherentSample(_ sources: [[String: Any]], registry: [String: Any],
                               pack: [String: Any], endUpdate: Any?, at date: Date) -> Sample? {
        var battery: [String: Any]?
        for source in sources {
            guard let type = source[kIOPSTypeKey] as? String, !type.isEmpty else { return nil }
            guard type == kIOPSInternalBatteryType else { continue }
            guard let present = flag(source[kIOPSIsPresentKey]) else { return nil }
            if !present { continue }
            guard battery == nil else { return nil }
            battery = source
        }
        var fields = registry
        fields["PackBatteryData"] = pack
        guard let battery, let stamp = number(fields["UpdateTime"]), number(endUpdate) == stamp,
              fields["BatteryInstalled"] == nil || flag(fields["BatteryInstalled"]) == true,
              let row = decode(battery, extras:fields, at:date), row.registryIsFresh(at:date),
              let capacity = integer(fields["CurrentCapacity"]),
              let maximum = integer(fields["MaxCapacity"]), maximum > 0, (0...maximum).contains(capacity),
              row.percent == Int((100 * Double(capacity) / Double(maximum)).rounded()),
              flag(fields["IsCharging"]) == row.charging, let connected = row.externalConnected,
              !row.onAC || connected, !row.charging || row.onAC,
              let current = row.milliamps, row.batteryWatts != nil,
              row.charging ? current >= 0 : current <= 0
        else { return nil }
        return row
    }

    static func decode(_ d: [String: Any], extras e: [String: Any], at date: Date) -> Sample? {
        guard let current = integer(d[kIOPSCurrentCapacityKey]),
              let max = integer(d[kIOPSMaxCapacityKey]), max > 0, (0...max).contains(current),
              let src = d[kIOPSPowerSourceStateKey] as? String,
              [kIOPSACPowerValue, kIOPSBatteryPowerValue].contains(src),
              let charging = flag(d[kIOPSIsChargingKey]) else { return nil }
        let percent = Int((100 * Double(current) / Double(max)).rounded())
        let pack = e["PackBatteryData"] as? [String: Any] ?? [:]
        let thermal = temperature(d[kIOPSTemperatureKey], pack: pack)
        let issue: TemperatureIssue?
        if thermal != nil { issue = nil }
        else if e["PackBatteryData"] == nil { issue = .packUnavailable }
        else if pack["Temperature"] == nil && pack["VirtualTemperature"] == nil { issue = .missing }
        else if let t = number(pack["Temperature"]), let v = number(pack["VirtualTemperature"]), t != v {
            issue = .disagreement
        } else { issue = .invalid }
        let updated = number(e["UpdateTime"]).flatMap { seconds -> Date? in
            guard seconds > 0, seconds <= date.timeIntervalSince1970 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        let nested = e["BatteryData"] as? [String: Any] ?? [:]
        // Diagnostic only. Do not mix raw counts from different registry levels.
        let counts = capacity(nested, source: "AppleSmartBattery.BatteryData")
            ?? capacity(e, source: "AppleSmartBattery")
            ?? capacity(pack, source: "AppleSmartBatteryPack.BatteryData")
        let attached = flag(e["ExternalConnected"])
        let adapter = e["AdapterDetails"] as? [String: Any]
        let rating = bounded(e["AdapterWatts"] ?? adapter?[kIOPSPowerAdapterWattsKey], 1...500)
        let telemetry = e["PowerTelemetryData"] as? [String: Any]
        // The two optional PowerTelemetryData fields are in mW on the tested Mac.
        // These are registry samples, not continuously measured wall power.
        func watts(_ key: String) -> Double? {
            bounded(telemetry?[key], 0...500_000).map { Double($0) / 1000 }
        }
        let voltage = bounded(e["Voltage"], 1000...30_000)
        let amps = bounded(e["Amperage"], -40_000...40_000)
        var batteryPower: Double?
        if let voltage, let amps {
            let power = Double(voltage) * Double(amps) / 1_000_000
            if abs(power) <= 500 { batteryPower = power }
        }
        let onAC = src == kIOPSACPowerValue
        let full = flag(e["FullyCharged"]) ?? flag(d[kIOPSIsChargedKey])
        let finishing = flag(d[kIOPSIsFinishingChargeKey]) == true
        let complete = full.map { $0 && current == max && onAC && attached != false && !charging && !finishing }
        return Sample(date: date, percent: percent, onAC: onAC,
                      charging: charging, temperatureC: thermal?.celsius,
                      cycles: bounded(e["CycleCount"], 0...100_000), millivolts: voltage,
                      milliamps: amps, externalConnected: attached,
                      rawCurrent: counts?.current, rawMax: counts?.maximum,
                      registryUpdatedAt: updated, temperatureSource: thermal?.source, temperatureIssue: issue,
                      rawCapacitySource: counts?.source,
                      adapterWatts: attached == false ? nil : rating,
                      systemLoadWatts: watts("SystemLoad"), inputWatts: watts("SystemPowerIn"),
                      batteryWatts: batteryPower, fullyCharged: complete)
    }

    private static func capacity(_ fields: [String: Any], source: String)
        -> (current: Int, maximum: Int, source: String)? {
        guard let current = integer(fields["AppleRawCurrentCapacity"]),
              let maximum = integer(fields["AppleRawMaxCapacity"]),
              maximum > 0, (0...maximum).contains(current) else { return nil }
        return (current, maximum, source)
    }

    // Truncating a fractional value or accepting false as 0 would invent idle current.
    private static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: n)
    }

    private static func bounded(_ value: Any?, _ range: ClosedRange<Int>) -> Int? {
        guard let n = integer(value), range.contains(n) else { return nil }
        return n
    }

    private static func flag(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func temperature(_ publicValue: Any?, pack: [String: Any])
        -> (celsius: Double, source: String)? {
        // IOPS reports degrees Celsius. Pack data is an uncalibrated display fallback only.
        if let t = number(publicValue), (-20...100).contains(t) {
            return (t, "IOPS.Temperature")
        }
        let keys = ["Temperature", "VirtualTemperature"].filter { pack[$0] != nil }
        guard let key = keys.first, let raw = number(pack[key]),
              raw.rounded() == raw, raw != 0, (-2000...10000).contains(raw),
              keys.allSatisfy({ number(pack[$0]) == raw }) else { return nil }
        return (raw / 100, "AppleSmartBatteryPack.BatteryData." + key)
    }

    // A multi-pack Mac needs pack-aware reconciliation. Don't choose one arbitrarily.
    private static func singlePack(_ battery: io_service_t) -> [String: Any]? {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(battery, kIOServicePlane, &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var pack: [String: Any]?
        while true {
            let child = IOIteratorNext(iterator)
            guard child != 0 else { break }
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "AppleSmartBatteryPack") != 0 else { continue }
            guard pack == nil,
                  let data = IORegistryEntryCreateCFProperty(child, "BatteryData" as CFString,
                                                             kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any] else { return nil }
            let allowed = ["Temperature", "VirtualTemperature", "AppleRawCurrentCapacity", "AppleRawMaxCapacity"]
            pack = data.filter { allowed.contains($0.key) }
        }
        // No child means no fallback data. Failed or ambiguous lookup returns nil.
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return pack ?? [:]
    }

    // Optional registry fields can disappear across OS releases.
    private static func extras() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var result = [String: Any]()
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            result["AdapterWatts"] = adapter[kIOPSPowerAdapterWattsKey]
        }
        for key in ["CycleCount","Voltage","Amperage","ExternalConnected","BatteryData","UpdateTime",
                    "PowerTelemetryData","FullyCharged",
                    "AppleRawCurrentCapacity","AppleRawMaxCapacity"] {
            result[key] = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        if result["AdapterWatts"] == nil,
           let adapter = IORegistryEntryCreateCFProperty(service, "AdapterDetails" as CFString,
               kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
            result["AdapterWatts"] = adapter[kIOPSPowerAdapterWattsKey]
        }
        result["PackBatteryData"] = singlePack(service)
        return result
    }
}
