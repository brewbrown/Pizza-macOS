// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Snapshot of powerd's registrations. A manual registration does not prove
/// enforcement: system maintenance can suspend it without removing the entry.
public enum PowerRegistration: Equatable, Sendable {
    case unknown, none, limit(Int), ambiguous

    /// Synchronous and read-only. Call from a worker, never the main actor.
    public static func read() -> Self {
        let process = LimitProcess(executable: URL(fileURLWithPath: "/usr/bin/pmset"), timeout: 3)
        guard let result = try? process.run(["-g", "battlimit"]) else { return .unknown }
        return parse(result)
    }

    // A manual limit may appear under more than one owner.
    // Validate the whole flat plist, including duplicate keys that conversion
    // to a dictionary via PropertyListSerialization could silently overwrite.
    static func parse(_ output: String) -> Self {
        guard output.utf8.count <= 65_536 else { return .unknown }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "No battery level limits set" { return .none }
        let header = "Battery level limits:"
        guard text.hasPrefix(header) else { return .unknown }
        let parser = Scanner(string: String(text.dropFirst(header.count)))
        parser.caseSensitive = true
        parser.charactersToBeSkipped = .whitespacesAndNewlines
        let scalar = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        func take(_ token: String) -> Bool { parser.scanString(token) != nil }
        func field() -> String? {
            let quoted = take("\"")
            guard let word = parser.scanCharacters(from: scalar),
                  !quoted || take("\"") else { return nil }
            return word
        }

        guard take("(") else { return .unknown }
        var limits = Set<Int>()
        var otherActive = false
        repeat {
            guard take("{") else { return .unknown }
            var fields = [String:String]()
            while !take("}") {
                guard let key = field(), fields[key] == nil, take("="),
                      let value = field(), take(";") else { return .unknown }
                fields[key] = value
            }
            guard let ended = fields["Terminated"], ended == "0" || ended == "1",
                  let reason = fields["chargeSocLimitReason"],
                  let raw = fields["chargeSocLimitSoc"], let soc = Int(raw),
                  String(soc) == raw, (1...100).contains(soc) else { return .unknown }
            if ended == "0" {
                if reason == "manualChargeLimit" { limits.insert(soc) }
                else { otherActive = true }
            }
        } while take(",")
        guard take(")"), parser.isAtEnd else { return .unknown }
        guard let value = limits.first else { return otherActive ? .unknown : .none }
        guard limits.count == 1, !otherActive else { return .ambiguous }
        return .limit(value)
    }
}
