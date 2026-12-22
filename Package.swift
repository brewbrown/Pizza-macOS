// swift-tools-version: 6.0
// SPDX-License-Identifier: MPL-2.0
import PackageDescription
let package = Package(
    name: "Pizza", platforms: [.macOS(.v13)],
    products: [
        .library(name: "PizzaCore", targets: ["PizzaCore"]),
        .executable(name: "pizza-probe", targets: ["PizzaProbe"]),
        .executable(name: "PizzaMenu", targets: ["PizzaMenu"])
    ],
    targets: [
        .target(name: "PizzaSignals"),
        .target(name: "PizzaCore", dependencies: ["PizzaSignals"]),
        .executableTarget(name: "PizzaProbe", dependencies: ["PizzaCore"]),
        .executableTarget(name: "PizzaMenu", dependencies: ["PizzaCore"]),
        .testTarget(name: "PizzaCoreTests", dependencies: ["PizzaCore"]),
        .testTarget(name: "PizzaMenuTests", dependencies: ["PizzaCore", "PizzaMenu"])
    ]
)
