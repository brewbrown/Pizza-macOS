// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class NativeDriverTests: XCTestCase, @unchecked Sendable {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("Pizza Native Fixture-\(UUID())", isDirectory: true)
    private let valid = #"{"manual":80,"levels":[80,85,90,95,100]}"#

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func put(_ text: String, in name: String = "response") throws {
        try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func calls() throws -> [String] {
        try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    // Only this temporary executable receives commands. Its entire state
    // consists of files in the per-test directory.
    private func fixture() throws -> NativeDriver {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tool = directory.appendingPathComponent("helper")
        try put(valid)
        try put(#"""
        #!/bin/sh
        set -eu
        cd "${0%/*}"
        printf '%s\n' "$*" >> calls
        case "$1" in
          read)
            [ "$#" -eq 1 ] || exit 64
            /bin/cat response
            if [ -f fail-read ]; then exit 1; fi
            ;;
          set)
            [ "$#" -eq 3 ] || exit 64
            if [ -f delay ]; then exec /bin/sleep 1; fi
            if [ -f fail-set ]; then exit 1; fi
            if [ -f external-change ]; then exit 5; fi
            if [ "$2 $3" = "95 80" ]; then
              printf '%s\n' '{"manual":80,"levels":[80,85,90,95,100]}' > response
              exit 0
            fi
            [ "$2" = 80 ] && [ "$3" = 95 ] || exit 65
            printf '%s\n' '{"manual":95,"levels":[80,85,90,95,100]}' > response
            ;;
          *) exit 64 ;;
        esac
        """#, in: "helper")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        return NativeDriver(testExecutable: tool, timeout: 3)
    }

    func testDiscoverReadAndCompareBeforeSetArguments() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        XCTAssertEqual(catalog.available, [80,85,90,95,100])
        XCTAssertEqual(try driver.read(catalog), 80)
        XCTAssertEqual(try calls(), ["read", "read"])
        try driver.write(95, expecting: 80, using: catalog)
        XCTAssertEqual(try calls().filter { $0.hasPrefix("set") }, ["set 80 95"])
        XCTAssertEqual(try driver.read(catalog), 95)
    }

    func testRejectsMalformedAndUnsupportedResponses() throws {
        let driver = try fixture()
        let invalid = [
            "", "{", "80", "{}", valid + "\n" + valid,
            #"{"manual":"80","levels":[80,85,90,95,100]}"#,
            #"{"manual":true,"levels":[80,85,90,95,100]}"#,
            #"{"manual":80,"levels":[80,false,90,95,100]}"#,
            #"{"manual":80,"levels":[80,85,85,90,95,100]}"#,
            #"{"manual":80,"levels":[80,85,90,95,105]}"#,
            #"{"manual":80,"levels":[80,81,85,90,95,100]}"#,
            #"{"manual":60,"levels":[60,80,85,90,95,100]}"#,
            #"{"manual":80,"levels":[85,90,95,100]}"#,
            #"{"manual":80,"levels":[]}"#,
            #"{"manual":80.5,"levels":[80,85,90,95,100]}"#
        ]
        for response in invalid {
            try put(response)
            XCTAssertThrowsError(try driver.discover(), "Accepted response: \(response)")
        }
        XCTAssertFalse(try calls().contains { $0.hasPrefix("set") })
    }

    func testReadRejectsChangedCapabilities() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        try put(#"{"manual":80,"levels":[80,90,95,100]}"#)
        XCTAssertThrowsError(try driver.read(catalog))
        XCTAssertEqual(try calls(), ["read", "read"])
    }

    func testStaleExpectedLimitCannotOverwriteCurrentValue() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        XCTAssertThrowsError(try driver.write(95, expecting: 85, using: catalog))
        XCTAssertEqual(try driver.read(catalog), 80)
        let setters = try calls().filter { $0.hasPrefix("set") }
        XCTAssertTrue(setters.isEmpty || setters == ["set 85 95"])
    }

    func testUnsupportedTargetAndExpectedValueNeverReachSetter() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        for unsupported in [60, 79, 81, 101] {
            XCTAssertThrowsError(try driver.write(unsupported, expecting: 80, using: catalog))
            XCTAssertThrowsError(try driver.write(95, expecting: unsupported, using: catalog))
        }
        XCTAssertFalse(try calls().contains { $0.hasPrefix("set") })
    }

    func testShortcutCatalogCannotAuthorizeNativeOperations() throws {
        let driver = try fixture()
        let list = ["Get", "80", "85", "90", "95", "100"]
            .map { "Pizza Limit \($0) (\(UUID()))" }.joined(separator: "\n")
        let foreign = try LimitCatalog(list: list)
        _ = try driver.discover()
        XCTAssertThrowsError(try driver.read(foreign))
        XCTAssertThrowsError(try driver.write(95, expecting: 80, using: foreign))
        XCTAssertFalse(try calls().contains { $0.hasPrefix("set") })
    }

    func testNonzeroExitRejectsValidOutputAndFailedWrite() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        try put("", in: "fail-set")
        XCTAssertThrowsError(try driver.write(95, expecting: 80, using: catalog))
        XCTAssertEqual(try driver.read(catalog), 80)
        try put("", in: "fail-read")
        XCTAssertThrowsError(try driver.read(catalog))
        XCTAssertThrowsError(try driver.discover())
        XCTAssertEqual(try calls().filter { $0.hasPrefix("set") }, ["set 80 95"])
    }

    func testDelayedSetterTimesOutWithoutReplay() throws {
        let driver = try fixture()
        let catalog = try driver.discover()
        try put("", in: "delay")
        let impatient = NativeDriver(testExecutable: directory.appendingPathComponent("helper"), timeout: 0.25)
        XCTAssertThrowsError(try impatient.write(95, expecting: 80, using: catalog))
        XCTAssertEqual(try calls().filter { $0.hasPrefix("set") }, ["set 80 95"])
    }

    func testNativeRoundTripSurvivesRestart() async throws {
        let driver = try fixture()
        let url = directory.appendingPathComponent("journal")
        let catalog = try driver.discover()
        let first = LimitController(driver:driver, storeURL:url, validate:{ _ in })
        _ = try await first.connect(catalog)
        let applied = try await first.apply(95)
        XCTAssertEqual(applied.restoreLimit,80)
        XCTAssertEqual(applied.outcome,.applied)
        let next = LimitController(driver:driver, storeURL:url, validate:{ _ in })
        let resumed = try await next.connect(catalog)
        XCTAssertEqual(resumed.restoreLimit,80)
        let restored = try await next.restore()
        XCTAssertEqual(restored.systemLimit,80)
        XCTAssertEqual(restored.outcome,.restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
        XCTAssertEqual(try calls().filter { $0.hasPrefix("set") }, ["set 80 95","set 95 80"])
    }

    func testNativePreflightDetectsExternalChangeBeforeWriting() async throws {
        let driver = try fixture()
        let url = directory.appendingPathComponent("journal")
        let c = LimitController(driver:driver, storeURL:url, validate:{ _ in })
        _ = try await c.connect(driver.discover())
        try put("", in:"external-change")
        do { _ = try await c.apply(95); XCTFail() }
        catch { XCTAssertEqual(error as? LimitError,.stale) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
        XCTAssertEqual(try driver.read(driver.discover()),80)
    }

    func testRecoveryRecordsAreBoundToOneBackend() throws {
        let native = try LimitCatalog(native:[80,85])
        let shortcut = try LimitCatalog(list:["Get","80","85"].map { "Pizza Limit \($0) (\(UUID()))" }.joined(separator:"\n"))
        for (a,b) in [(native,shortcut),(shortcut,native)] {
            XCTAssertThrowsError(try a.validateRecovery(from:b, original:80, target:85))
        }
        let changed = try LimitCatalog(native:[80,85,90])
        XCTAssertThrowsError(try changed.validateRecovery(from:native, original:80, target:85))
    }

    func testTrialRangePreservesTheAdvertisedCatalogAndRequiresAnExactStep() throws {
        let driver = try fixture()
        for n in [40,45,50,55,60,65,70,75] {
            try put(#"{"manual":\#(n),"levels":[80,85,90,95,100],"trial60":true,"trialRange":true}"#)
            let catalog = try driver.discover()
            XCTAssertEqual(catalog.permitsTrial(n),n >= 50)
            XCTAssertEqual(catalog.permitsTrial(n,allowDescent:true),n >= 50)
            XCTAssertEqual(catalog.available,[80,85,90,95,100])
            XCTAssertEqual(try driver.read(catalog),n)
        }
        for raw in [
            #"{"manual":41,"levels":[80],"trial60":true,"trialRange":true}"#,
            #"{"manual":39,"levels":[80],"trial60":true,"trialRange":true}"#,
            #"{"manual":76,"levels":[80],"trial60":true,"trialRange":true}"#,
            #"{"manual":55,"levels":[80],"trial60":true}"#,
            #"{"manual":80,"levels":[80],"trial60":false,"trialRange":true}"#
        ] {
            try put(raw)
            XCTAssertThrowsError(try driver.discover())
        }
        XCTAssertTrue(try calls().allSatisfy { $0 == "read" })
    }

    func testAdvertisedLowLevelsCannotBypassRetiredTargetPolicy() throws {
        let driver = try fixture()
        for levels in [[80,85,100], [40,45,50,60,80,85,100]] {
            let catalog = try LimitCatalog(native:levels,experimental:true)
            XCTAssertEqual(catalog.available,[80,85,100])
            for retired in [40,45] {
                XCTAssertTrue(catalog.acceptsReading(retired))
                for from in [40,45,60,80,85,100] {
                    XCTAssertThrowsError(try driver.write(retired,expecting:from,using:catalog))
                    XCTAssertThrowsError(try driver.writeWithDescent(retired,expecting:from,using:catalog))
                }
                XCTAssertThrowsError(try driver.write(85,expecting:retired,using:catalog))
                XCTAssertThrowsError(try driver.write(60,expecting:retired,using:catalog))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("calls").path))
    }

    func testTrialWritesRequireEightyAndCannotDescendToStandardLevels() throws {
        let driver = try fixture()
        let catalog = try LimitCatalog(native:[80,85,100],experimental:true)
        XCTAssertThrowsError(try driver.write(45,expecting:55,using:catalog))
        XCTAssertThrowsError(try driver.write(55,expecting:85,using:catalog))
        XCTAssertThrowsError(try driver.write(85,expecting:55,using:catalog))
        XCTAssertThrowsError(try driver.writeWithDescent(55,expecting:85,using:catalog))
        XCTAssertThrowsError(try driver.writeWithDescent(80,expecting:55,using:catalog))
        XCTAssertThrowsError(try driver.writeWithDescent(85,expecting:80,using:catalog))
        XCTAssertThrowsError(try driver.writeWithDescent(42,expecting:80,using:catalog))
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("calls").path))
    }
}
