// SPDX-License-Identifier: MPL-2.0
import Foundation

public enum PizzaLanguage: String, Sendable, CaseIterable {
    case system, english = "en", korean = "ko"
    public static let preferenceKey = "pizzaLanguage"

    // Resolve once so open panels, pending alerts and the menu use the same language.
    public static let atLaunch = PizzaLanguage(rawValue: UserDefaults.standard.string(forKey: preferenceKey) ?? "") ?? .system
    public static let current = atLaunch.resolved(preferences: Locale.preferredLanguages)

    public func resolved(preferences: [String]) -> Self {
        guard self == .system else { return self }
        for identifier in preferences {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "ko": return .korean
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    // Leave enum raw values and persisted identifiers intact.
    public func label(_ source: String) -> String {
        // Normalize the legacy current unit for display in either language.
        let key = source == DeskFlow.idle.rawValue ? "외부 전원 · 배터리 0 mA" : source
        guard self == .english else { return key }
        guard let translated = Self.englishText[key] else {
            assertionFailure("Missing translation for \(key)")
            return key
        }
        return translated
    }
}

/// Interpolation values are captured separately, so names and numbers can be
/// reordered in translation and are never interpreted as format strings.
public struct PizzaMessage: ExpressibleByStringInterpolation {
    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var key = ""
        fileprivate var arguments: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {
            key.reserveCapacity(literalCapacity)
            arguments.reserveCapacity(interpolationCount)
        }
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) {
            key += "{\(arguments.count)}"
            arguments.append(String(describing: value))
        }
    }

    private let key: String
    private let arguments: [String]

    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }

    public init(stringInterpolation value: StringInterpolation) {
        key = value.key
        arguments = value.arguments
    }

    public func rendered(in language: PizzaLanguage) -> String {
        let template = language.label(key)
        guard !arguments.isEmpty else { return template }
        var result = ""
        var rest = template[...]
        while let start = rest.firstIndex(of: "{"),
              let end = rest[start...].firstIndex(of: "}"),
              let index = Int(rest[rest.index(after: start)..<end]), arguments.indices.contains(index) {
            result += rest[..<start]
            result += arguments[index]
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}

public func tr(_ message: PizzaMessage) -> String {
    message.rendered(in: .current)
}
