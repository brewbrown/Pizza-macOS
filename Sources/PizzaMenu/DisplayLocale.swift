// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

extension PizzaLanguage {
    // Keep the user's region while matching the selected interface language.
    static var displayLocale: Locale {
        var components = Locale.Components(locale: .current)
        components.languageComponents.languageCode = Locale.LanguageCode(current.rawValue)
        components.languageComponents.script = nil
        return Locale(components: components)
    }
}

extension Date {
    func pizzaFormatted(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        formatted(Date.FormatStyle(date: date, time: time, locale: PizzaLanguage.displayLocale))
    }
}
