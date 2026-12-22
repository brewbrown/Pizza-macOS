<!-- SPDX-License-Identifier: MPL-2.0 -->
# Pizza 0.9.38 sources and references

**English** · [한국어](REFERENCES.ko.md) · [Pizza](README.md)

## What the repository contains

| Component | Implementation |
| --- | --- |
| UI and history | [PizzaMenu](Sources/PizzaMenu) uses SwiftUI and AppKit. [History.swift](Sources/PizzaCore/History.swift) manages local readings. |
| Battery and power | [Reader.swift](Sources/PizzaCore/Reader.swift) interprets IOKit data. [Registration.swift](Sources/PizzaCore/Registration.swift) reads registered power policies. |
| Charge control | [PizzaPower.m](Native/PizzaPower.m) calls the private PowerUI interface. [SessionIO.m](Native/SessionIO.m) includes the privileged path for low limits. |
| Recovery | [SessionEngine.swift](Sources/PizzaCore/SessionEngine.swift) decides state transitions. [SessionJournal.swift](Sources/PizzaCore/SessionJournal.swift) handles recovery records. |
| Visual assets | The project’s generated [slice artwork](Resources/PizzaSlice.png) feeds the [app icon generator](Scripts/make-pizza-icons.swift). [PizzaMenuIcon.swift](Sources/PizzaMenu/PizzaMenuIcon.swift) draws the menu bar symbols separately. |

[Package.swift](Package.swift) references local targets only. There are no external Swift package downloads. Native builds require Swift, Objective-C, C and the macOS SDK. Apple framework binaries are not included.

The [dashboard](Screenshots/overview.png) and [menu](Screenshots/menu.png) previews render the SwiftUI views with simulated readings. They do not use a live charging session or personal history.

## Design references

| Source | What we examined | How it informed Pizza |
| --- | --- | --- |
| [Apple charging limits](https://support.apple.com/en-us/102338) | System limits and charge calibration | Show target and actual charge separately. An overshoot alone does not prove failure. |
| [Ampere recovery records](https://github.com/az-code-lab/ampere/blob/8a9c542a9a2bc079e990d40b56f6978bb4714eeb/Sources/SMCWriter/main.swift#L456-L502) and [exit monitoring](https://github.com/az-code-lab/ampere/blob/8a9c542a9a2bc079e990d40b56f6978bb4714eeb/Sources/SMCWriter/main.swift#L713-L748) | Preserving state and recovering outside the app | Check the recovery record before changing a limit. Let the helper evaluate recovery on exit. |
| [Chargectl control state](https://github.com/tyldra/chargectl/blob/b418ac603ab3fba2c9ec911cd0ea70d36b302e22/Daemon/ChargeController.swift#L209-L256) and [capability checks](https://github.com/tyldra/chargectl/blob/b418ac603ab3fba2c9ec911cd0ea70d36b302e22/Daemon/MacOSChargeLimit.swift#L57-L83) | Sensor errors, external changes and OS differences | Pause changes when data is uncertain and respect external settings. |
| [ChargePlan](https://github.com/wixe/chargeplan) and [batt discussion on macOS 27](https://github.com/charlie0129/batt/pull/166) | Low-limit refusals and OS-specific behavior | Treat targets below 80% as experimental and recheck the system after a request. |
| [AlDente issue 1846](https://github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring/issues/1846) | Charge above a limit during calibration | Distinguish registration from actual charging behavior. |

The recovery design notes record that Ampere and Chargectl code and tests were studied without copying their implementations. The reviewed distribution does not directly build or link those projects or bundle their apps or helpers. This review did not trace every historical line of code. Observations reported by other projects do not establish Pizza’s hardware behavior. See [compatibility](README.md#compatibility).

## Licensing

The [MPL 2.0](LICENSE) covers Pizza’s code, including its icon tools. See [brand and icon policy](BRAND.md) for the artwork. Third-party materials remain subject to their respective terms. Linking a project does not grant rights to its code, documentation, trademarks or images.
