<!-- SPDX-License-Identifier: MPL-2.0 -->
<img src="Resources/PizzaSlice.png" width="88" alt="Pizza slice">

**English** · [한국어](README.ko.md)

# Pizza 0.9.38

**Monitor battery level, estimated temperature and power flow from the menu bar of an Apple Silicon MacBook.** Compare adapter input with Mac power use, check the charge limit registered by macOS and request a one-time full charge before heading out.

Development build 50 · Helper protocol 48 · **English and Korean interface and documentation**

[Quick start](#quick-start) · [Compatibility](#compatibility) · [Build and verify](#build-and-verify) · [Moving from 0.9.36](#moving-from-0936) · [References](REFERENCES.md) · [Changes](CHANGELOG.md)

> [!WARNING]
> This is experimental source code. Hardware charge control and recovery have not been verified on 0.9.38. The native app uses private macOS interfaces. Targets below 80% require a privileged helper and can drain the battery while plugged in. If an earlier version is managing a limit, leave it running and do not launch this build or install its helper.

<img src="Screenshots/overview.png" width="754" alt="English dashboard showing an 80% limit, adapter input, Mac power use, battery level, battery power and temperature over one hour">

*Both previews on this page use the 0.9.38 SwiftUI views with simulated readings. They illustrate the interface. Hardware testing is still pending.*

## Quick start

Use a Mac with Swift 6 and Xcode with the macOS 26 SDK or later. Open Terminal in the folder containing `Package.swift` and run the entire block. It removes the temporary build directory on exit and installs neither the app nor the helper.

```sh
(
  set -e
  work="$(mktemp -d "${TMPDIR:-/tmp}/pizza-test.XXXXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  export TMPDIR="$work"
  swift test --scratch-path "$work/swiftpm"
)
```

**Reading the results** — Version 0.9.38 runs 332 tests with XCTest. Depending on the toolchain, you may see one total or separate summaries for the core (302) and menu (30). Check for `0 failures` in each XCTest summary and a successful command exit. A separate Swift Testing summary may end with `0 tests` because this project uses XCTest.

The app distinguishes the target you chose from the limit macOS reports. A registered limit alone does not prove that the battery will stay at that level. See [Apple’s guide to charging limits](https://support.apple.com/en-us/102338) for the system settings. Pizza does not predict battery lifespan.

## Compatibility

| Task | Requirements and limits |
| --- | --- |
| Build the native app | Apple Silicon, macOS 26.4 or later. Standard limit control uses the private PowerUI interface. On macOS 27 and later, the native app blocks limit changes outside the configuration below. |
| Manage a 50–75% limit | **Apple Silicon, macOS 27, build `26C62`, firmware `mBoot-20457.61.4`**. All must match. The matching privileged helper, an 80% starting limit and additional checks are required. |
| Build the Shortcuts comparison app | Targets macOS 13 or later. Changing a limit requires Apple Silicon, macOS 26.4 or later and separately configured shortcuts. |

## Build and verify

Only the **native app** manages 50–75% limits and includes `PizzaReturn`, which attempts to restore the previous limit after an unexpected exit during a top-up. The **Shortcuts comparison app** can set 80–100% in steps of five. Selecting a lower target does not send a low-limit request. This build has no separate exit watcher. Do not rely on automatic restoration after a force quit.

For the comparison app, configure `Pizza Limit Get` to return the current limit as a number or percentage. Provide a setter named for each target and restoration value, such as `Pizza Limit 80`. A top-up also requires `Pizza Limit 100`. Use unique names. Shortcuts are not bundled.

**Toolchain** — Full checks require Apple Silicon, Swift 6, Xcode with the macOS 26.4 SDK or newer, and Python 3. Local verification used Xcode 27.3, Swift 6.4.4, macOS SDK 27.3 and Python 3.14.6. The table above lists runtime requirements. Even SwiftPM tests compile SwiftUI’s `glassEffect` and need a macOS 26 or newer SDK.

Run both commands from the project root as a regular user. The first checks both languages and the developer tool. The second builds both apps, checks ad hoc signatures and helpers, and simulates recovery and updates. It removes temporary apps and packages on exit. Neither command installs software, controls charging or publishes artifacts.

```sh
Scripts/test-languages.sh
Scripts/test-builds.sh
```

To keep local app builds for inspection, run these commands separately.

```sh
Scripts/build-menu.sh --native
Scripts/build-menu.sh --shortcuts
```

Without overrides the build directories are `.build/0.9.38/native` and `.build/0.9.38/shortcuts`. The build stops if the destination already contains `Pizza.app`. Point `PIZZA_APP_DIR` to an empty directory for another build.

### Build the native helper packages locally

After `Scripts/build-menu.sh --native`, run this from the same checkout’s root as a regular user. Pass the directory containing the freshly built native `Pizza.app`. If you set `PIZZA_APP_DIR`, replace the default directory below with that path. The Shortcuts build is incompatible.

```sh
Scripts/package-control.sh .build/0.9.38/native
```

The script creates three unsigned packages beside the app. It does not install or upload them.

- `PizzaControl.pkg` installs the helper for this build.
- `RemovePizzaControl.pkg` removes the helper.
- `PizzaUpdate.pkg` approves a handoff to a higher build using the same helper protocol (48). Never use it to migrate from 0.9.36.

**Keep these packages local.** Leave them unopened while a trial is active or pending, or recovery is incomplete.

## Developer tool and offline example

`pizza-probe` never changes the charge limit. This example reads a single simulated sample, so the result is `inconclusive`. It needs no battery or Shortcuts access. Run the entire block to clean up the temporary build and sample file on exit.

```sh
(
  set -e
  work="$(mktemp -d "${TMPDIR:-/tmp}/pizza-probe.XXXXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  export TMPDIR="$work"
  swift build --product pizza-probe --scratch-path "$work/build"
  probe="$(swift build --show-bin-path --scratch-path "$work/build")/pizza-probe"
  "$probe" --help
  printf '%s\n' '{"date":"2025-01-01T00:00:00Z","percent":55,"onAC":true,"charging":false}' > "$work/sample.jsonl"
  "$probe" --assess "$work/sample.jsonl" --target 55
)
```

`--assess` expects sample JSONL. If you omit the target, it uses the stored target or 60% if absent. The 40% and 45% values support historical analysis only. The assessment skips the first ten minutes and evaluates the next hour. Use `--no-switching-confirmed` only with independent evidence of uninterrupted adapter use. With no arguments the probe prints one live reading. `--check-shortcuts` checks configured shortcuts. Keep real captures private.

## Local records

Battery history retains seven days of readings and 90 days of daily summaries. In 0.9.38, turning off or deleting history still allows separate diagnostic logging in `~/Library/Application Support/Pizza/LongObservation`. Entries can include timestamps, battery level, temperature, current and charge state. This version has no automatic expiry for diagnostics. Recovery records and exported files are separate.

## Using the interface

**Settings → General → Language** offers **Follow System**, **English** and **한국어**. By default, Pizza follows the first supported language in the macOS preferred list, including the per-app preference. If neither is listed, it uses English. A selection in Pizza takes priority until you choose Follow System again.

Changes take effect at the next launch. Pizza does not restart itself. Keep a running trial or managed session open. System dialogs and separate administrator tools may use their own language settings.

<img src="Screenshots/menu.png" width="350" alt="Dark menu bar popover with a charge limit slider, one-time full charge, discharge and restore buttons, and one hour of simulated readings">

| Control | What it does |
| --- | --- |
| Charge Limit · 충전 한도 | Select 50–100% in steps of five. The selected target and confirmed limit are shown separately if they differ. |
| Top Up Once · 1회 완충 | Request a full charge or end it early. Restore an active low limit to 80% first. |
| Details · 상세 보기 | Compare power, battery level and temperature at the same time by hovering over a graph. Check limit registration and recovery on the left. |
| History · 기록 | Review daily summaries, export CSV or delete saved data. Viewing a graph does not enable recording. Turning recording off leaves existing history available. |
| Settings · 설정 | Both builds offer language, appearance, battery alerts, a full-charge timeout, diagnostics and limit status. Only the **native app** offers Open Pizza at login, Charge helper management and removal of the legacy 50% reapply helper. |

Click the slice in the menu bar to open the popover. Drag its title to move it. A yellow slice signals a warning. Hover over it to read the reason. On the charts, solid blue is adapter input and dashed orange is Mac power use. Equal readings overlap. Green shows battery level, purple shows battery power and solid orange shows estimated temperature. Gaps indicate missing samples.

## Moving from 0.9.36

1. Finish any active trial or one-time full charge in the previous app and verify recovery. For a low-limit trial, confirm that both the saved and registered limits are back at 80%. Keep pending receipts and compatibility links intact.
2. Quit the previous app once recovery is complete. The new app defers startup while the earlier app or unfinished recovery state remains. It cannot take over a 0.9.36 trial.
3. Optionally, before first launch, run `./Pizza.app/Contents/MacOS/PizzaMenu --import-0.9.36` from the folder containing the new app. This imports appearance, popover theme, low-battery notification and full-charge timeout preferences once. Existing new settings take precedence. Limits, recording, history, login items, trial state and administrator approvals stay separate.
4. Low-limit management needs `PizzaControl.pkg` from the same build. Do not use `PizzaUpdate.pkg` for this migration. Live handoff requires a higher build sharing protocol 48.

Legacy identifiers are confined to the [migration boundary](Sources/PizzaCore/Migration/Legacy036.swift) and [installer session check](Scripts/Migration/previous-session.txt). Rename all comparison shortcuts together, for example `Pizza Limit Get` and `Pizza Limit 80`. Do not mix naming schemes or run both apps together.

## How low limits work in the native app

Start with 80% both saved and registered in macOS. Releasing the slider at 50–75% requests a change. Without external power the request waits and can be canceled. If the battery is above target, it may discharge on AC power. Restore to 80% before switching low targets, selecting 85–100% or requesting a full charge.

The helper checks the app and its exit monitor before lowering the limit. Closing the window or sleeping leaves management active. On quit the helper evaluates whether it can restore 80%. It checks recovery conditions and requires the saved and registered values to match Pizza’s target. It leaves conflicting policies alone. After a return to 80%, explicitly reapply a lower limit from Details if appropriate.

When the Mac is plugged in, Pizza warns if the battery stays at least ten percentage points below the target without charging for five minutes. It also warns if charging continues for five minutes at more than two percentage points above the target. Pizza attempts automatic restoration only once, and only when both limit readings match and power, thermal and sensor checks pass. Check the outcome in the app if prompted.

The app checks about every five seconds while visible, every 30 seconds during charge or discharge and every five minutes when stable. Monitoring pauses during sleep and refreshes after wake or a power change. Quitting stops notifications and low-limit reapplication. In the native app, a separate user-level watcher handles one-time full charge recovery after an unexpected exit or an app move, replacement or deletion. Removing the privileged service requires the separate removal package.

## Project map

| Path | Responsibility |
| --- | --- |
| [PizzaCore](Sources/PizzaCore) | Measurements, limit policy, history and recovery |
| [PizzaMenu](Sources/PizzaMenu) | SwiftUI menu, charts, settings and single-instance management |
| [PizzaSignals](Sources/PizzaSignals) and [PizzaProbe](Sources/PizzaProbe) | Process signals and the read-only `pizza-probe` tool |
| [Native](Native) | PizzaPower, PizzaSession, PizzaReturn and privileged helper integration |
| [Lab](Lab), [Tests](Tests), [Scripts](Scripts) | Simulations, tests, builds and packaging |

The native and comparison bundle IDs are `local.pizza.battery.native` and `local.pizza.battery.preview`. Both use `Pizza.app/Contents/MacOS/PizzaMenu`. User history and locks live in `~/Library/Application Support/Pizza`. Administrator session files live in `/private/var/db/local.pizza.session`. The helper service is `local.pizza.control`.

## Reporting issues and contributing

Use the [public issue forms](https://github.com/brewbrown/Pizza-macOS/issues/new/choose) for bugs and feature requests in English or Korean. [Report security issues privately](https://github.com/brewbrown/Pizza-macOS/security/advisories/new).

For ordinary bugs, include the app and OS versions, build type, steps, expected result and actual result. Use simulated data. Keep personal logs, CSV files, serial numbers, account names, paths and approval files private. You do not need to reproduce a charging change on hardware. See [Contributing](CONTRIBUTING.md) and the [security reporting policy](SECURITY.md).

## License and attribution

The [Mozilla Public License 2.0](LICENSE) covers the project’s original source, tests, scripts, configuration and documentation text. This includes the single-value file `Scripts/Migration/previous-session.txt`. When distributing covered software, retain the notices and make the covered source, including modifications, available under the MPL. Tell binary recipients how to obtain that version’s source. A private link they cannot open is insufficient.

The icon generator and menu bar drawing code are MPL-licensed. The [brand and icon policy](BRAND.md) covers the name and artwork separately. Both app builds include `LICENSE` and `BRAND.md` in `Contents/Resources`. See [references and provenance](REFERENCES.md) for the design sources. This source distribution excludes personal measurements, earlier releases, diagnostics, design drafts and development backups.
