// SPDX-License-Identifier: MPL-2.0
import Foundation

public enum PizzaPaths {
    public static let nativeID = "local.pizza.battery.native"
    public static let previewID = "local.pizza.battery.preview"
    public static let support = URL.applicationSupportDirectory.appending(path: "Pizza", directoryHint: .isDirectory)
    public static let history = support.appending(path: "history-v1.json")
    public static let observations = support.appending(path: "LongObservation", directoryHint: .isDirectory)
    public static let sessionDirectory = "/private/var/db/local.pizza.session"
}
