<!-- SPDX-License-Identifier: MPL-2.0 -->
# Changelog

**English** · [한국어](CHANGELOG.ko.md) · [Pizza](README.md)

## 0.9.38 — Unreleased

- Clarified in the History view and deletion flow that separate diagnostic logging continues when battery history is turned off or deleted. Diagnostic logs have no automatic expiry.
- Documented how to build all three native helper packages locally and when to use each one. Fixed percentage ranges in the Korean README.
- Expanded Git ignore rules for local records, diagnostics and helper update approvals (`client.active` and `client.pending`).
- Explained the XCTest summaries in the quick start. The quick test and offline probe examples now remove their temporary files on exit.
- Documented build differences, toolchains and local records. Added `pizza-probe` help, an offline example and automated checks for both apps and their helpers.
- Added English and Korean menus, settings, charts, accessibility labels, alerts and recovery messages. The app follows macOS by default and falls back to English.
- Shortened warnings, uncertain charging states, retention details and compatibility notices for compact views. Tooltips and accessibility labels retain the full messages. Clarified limit and power labels and standardized current units.
- Added a language picker under Settings → General. The selection applies on the next launch without interrupting an active session.
- Updated both app builds to 50. Helper protocol 48, stored identifiers and charge control rules are unchanged.
- Verified with simulated data. Hardware charge control and recovery remain unverified on this build.

## 0.9.37 — Unreleased

Development build 49 · Helper protocol 48 · [Compatibility](README.md#compatibility)

- **Migration** — The new app and helper use Pizza identifiers. Older state is checked before startup. Selected preferences can be imported once. Active 0.9.36 trials cannot transfer. [Migration guide](README.md#moving-from-0936)
- **Charging** — Clarified the exact macOS 27 build and firmware required for 50–75% management and added a regression test for mismatches and missing values. The eligibility rules are unchanged.
- **UI** — Updated the slice artwork, removed two deprecated SwiftUI change handlers on newer systems and kept the macOS 13 fallback. The session disclosure indicator no longer depends on Korean wording.
- **Documentation** — Added English and Korean guides, simulated interface previews, a security policy and contribution instructions. The app interface remains Korean.
- **Licensing** — Applied [MPL 2.0](LICENSE) to the source with a separate [brand and icon policy](BRAND.md).

Hardware charge control and recovery on 0.9.37 remain unverified. This entry tracks development source. No signed and notarized release is available.

## 0.9.36 — Migration baseline

Keep the previous app and helper in place until all pending trials, one-time full charges and recovery work are complete. Earlier local builds and measurements are outside this repository.
