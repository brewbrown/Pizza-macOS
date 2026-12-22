// SPDX-License-Identifier: MPL-2.0
#if PIZZA_NATIVE || SWIFT_PACKAGE
import Foundation

/// Only the local build ships the private framework adapter. The main process
/// uses a bounded subprocess so a failed service cannot block the window.
public struct NativeDriver: LimitDriver {
    private let process: LimitProcess
    private struct Report: Decodable {
        let levels: [Int]
        let manual: Int
        let trial60: Bool?
        let trialRange: Bool?
    }
    public init() {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PizzaPower")
        process = LimitProcess(executable: tool, timeout: 8)
    }
    init(testExecutable: URL, timeout: TimeInterval) {
        process = LimitProcess(executable: testExecutable, timeout: timeout)
    }
    private func snapshot() throws -> (catalog: LimitCatalog, manual: Int) {
        let text = try process.run(["read"])
        guard let state = try? JSONDecoder().decode(Report.self, from: Data(text.utf8)),
              state.trialRange != true || state.trial60 == true else { throw LimitError.malformed }
        let catalog = try LimitCatalog(native: state.levels, experimental: state.trial60 == true,
                                       supportsRange: state.trialRange == true)
        guard catalog.acceptsReading(state.manual) else { throw LimitError.malformed }
        return (catalog, state.manual)
    }
    public func discover() throws -> LimitCatalog { try snapshot().catalog }
    public func read(_ catalog: LimitCatalog) throws -> Int {
        guard catalog.nativeLevels != nil else { throw LimitError.changed }
        let state = try snapshot()
        guard state.catalog == catalog else { throw LimitError.changed }
        return state.manual
    }
    public func write(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws {
        #if PIZZA_NATIVE
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 || ChargePlatform.compatible else { throw LimitError.unsupported }
        #endif
        guard catalog.nativeLevels != nil else { throw LimitError.changed }
        try catalog.require(level)
        try catalog.require(expecting)
        if LimitCatalog.recordedTrialLevels.contains(level) || LimitCatalog.recordedTrialLevels.contains(expecting) {
            guard (expecting == 80 && catalog.permitsTrial(level)) ||
                  (level == 80 && catalog.acceptsTrialReading(expecting)) else { throw LimitError.lowPreflight }
        }
        guard expecting != level else { return }
        _ = try process.run(["set", String(expecting), String(level)])
    }

    public func writeWithDescent(_ level: Int, expecting: Int, using catalog: LimitCatalog) throws {
        #if PIZZA_NATIVE
        guard ChargePlatform.compatible else { throw LimitError.unsupported }
        #endif
        guard expecting == 80, catalog.permitsTrial(level, allowDescent: true),
              catalog.available.contains(80) else { throw LimitError.lowPreflight }
        _ = try process.run(["trial-descent", "80", String(level)])
    }
}
#endif
