// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import XCTest
@testable import PizzaCore

final class MigrationTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory).resolvingSymlinksInPath()

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testNewNamespaceIsIndependent() throws {
        XCTAssertEqual(PizzaPaths.nativeID, "local.pizza.battery.native")
        XCTAssertEqual(PizzaPaths.previewID, "local.pizza.battery.preview")
        XCTAssertEqual(PizzaPaths.support.lastPathComponent, "Pizza")
        XCTAssertEqual(PizzaPaths.history.deletingLastPathComponent().path, PizzaPaths.support.path)
        XCTAssertEqual(PizzaPaths.observations.deletingLastPathComponent().path, PizzaPaths.support.path)
        XCTAssertEqual(TopUpRecovery.journal.deletingLastPathComponent().path, PizzaPaths.support.path)
        XCTAssertEqual(UpdateTicket.directory, "/private/var/db/local.pizza.session/")
        XCTAssertNotEqual(PizzaPaths.sessionDirectory, Legacy036.sessionDirectory)
        XCTAssertEqual(ChargePlatform.revision, 48)
        XCTAssertFalse(Legacy036.matches(bundleID: PizzaPaths.nativeID, executable: "PizzaMenu"))
    }

    func testPreviousMenuAndPendingRecoveryBlockLaunch() throws {
        XCTAssertNil(try Legacy036.reservePreviousMenu(at: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        try withExtendedLifetime(try MenuProcessLock(directory: directory)) {
            XCTAssertThrowsError(try Legacy036.reservePreviousMenu(at: directory)) {
                XCTAssertEqual($0 as? MenuProcessLock.Failure, .occupied)
            }
        }
        let receipt = directory.appending(path: "limit-session-v1.json")
        let bytes = Data("pending".utf8)
        try bytes.write(to: receipt)
        XCTAssertThrowsError(try Legacy036.reservePreviousMenu(at: directory)) {
            XCTAssertEqual($0 as? Legacy036.TransitionError, .unfinished)
        }
        XCTAssertEqual(try Data(contentsOf: receipt), bytes)
        try FileManager.default.removeItem(at: receipt)
        try withExtendedLifetime(try Legacy036.reservePreviousMenu(at: directory)) {
            XCTAssertThrowsError(try MenuProcessLock(directory: directory))
        }
    }

    func testPreviousControllerLeasePreventsConcurrentWriters() throws {
        // Foundation can present /private/var as /var, a symlink rejected by O_NOFOLLOW_ANY.
        let base = try XCTUnwrap(realpath(directory.deletingLastPathComponent().path, nil))
        defer { free(base) }
        let path = String(cString: base) + "/" + directory.lastPathComponent
        XCTAssertNil(try Legacy036.reserveController(in: path, owner: geteuid()))
        try withExtendedLifetime(try SessionJournal(directory: path, owner: geteuid())) {
            XCTAssertThrowsError(try Legacy036.reserveController(in: path, owner: geteuid()))
        }
        let fd = try XCTUnwrap(Legacy036.reserveController(in: path, owner: geteuid()))
        defer { Darwin.close(fd) }
        XCTAssertThrowsError(try SessionJournal(directory: path, owner: geteuid()))
    }

    func testOnlyExplicitUIChoicesAreEligible() throws {
        let old: [String:Any] = ["pizzaAppearance": 2, "pizzaThreshold": 55,
            "pizzaDarkPopover": true, "topUpHours": 99, "recording": true,
            "careRange": [50,55], "preferredLimit": 50, "client.active": "old"]
        let result = try Legacy036.preferences(from: old, existing: ["pizzaAppearance": 0])
        XCTAssertEqual(Set(result.keys), ["pizzaThreshold", "pizzaDarkPopover", "didImport036"])
        XCTAssertEqual(result["pizzaThreshold"] as? Int, 55)
        XCTAssertThrowsError(try Legacy036.preferences(from: old, existing: result))
        XCTAssertThrowsError(try Legacy036.preferences(from: ["pizzaThreshold": 101], existing: [:]))
    }
}
