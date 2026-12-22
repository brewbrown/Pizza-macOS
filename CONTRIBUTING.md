<!-- SPDX-License-Identifier: MPL-2.0 -->
# Contributing to Pizza

**English** · [한국어](CONTRIBUTING.ko.md) · [Pizza](README.md)

## Start with a small change

English and Korean reports are welcome. Search [Issues](https://github.com/brewbrown/Pizza-macOS/issues) for a related report. Include the version, macOS version, build type, steps and expected and actual behavior. For sensitive reports, follow [SECURITY.md](SECURITY.md).

Use a branch based on the latest `main` in your authorized checkout or fork. Keep each pull request focused. Use a short English commit subject when possible. Preserve existing history and license notices. Cite the source and license of any external material in [References](REFERENCES.md). Follow the [brand policy](BRAND.md) for artwork.

## Verify without changing a Mac’s charge settings

Run [`Scripts/test-languages.sh`](Scripts/test-languages.sh) from the repository root with Xcode and Python 3 installed. It builds the tests once and runs them in English and Korean without changing your Mac’s language settings. [GitHub Actions](.github/workflows/tests.yml) also runs [`Scripts/test-builds.sh`](Scripts/test-builds.sh) in a separate job. Both checks run on pushes to `main` and pull requests targeting `main`.

See [Build and verify](README.md#build-and-verify) for both app targets and the simulated checks. Use synthetic inputs and temporary directories. Do not install the helper, run a live update or change charging settings to test a contribution.

For charge or recovery changes, describe the affected states, failure handling and regression tests. Treat unavailable readings and external changes explicitly. Keep platform checks in place. For UI changes, use simulated screenshots with no personal data. Keep English and Korean documentation in sync.

## Before submitting

Review `git diff --cached` and `git status --short --untracked-files=all`. Keep releases, logs, private notes, real measurements and user paths out of the patch. Explain the problem, what changed, tests run and any checks still pending. Distinguish simulation results from hardware observations.
