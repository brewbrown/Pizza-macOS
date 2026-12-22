// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import XCTest
@testable import PizzaCore

final class SessionJournalTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let fm = FileManager.default
    private var receipt: URL { folder.appending(path: SessionJournal.fileName) }
    private var lock: URL { folder.appending(path: SessionJournal.lockName) }
    private let initial = SessionReceipt(id: UUID(), target: 50, started: Date(), phase: .pending)

    private func open() throws -> SessionJournal {
        try SessionJournal(directory: folder.path, owner: geteuid())
    }

    private func inspect() -> JournalView {
        SessionJournal.inspect(directory: folder.path, owner: geteuid())
    }

    override func tearDown() {
        try? fm.removeItem(at: folder)
        super.tearDown()
    }

    func testReadOnlyInspectionAndRestartWithPendingReceipt() throws {
        XCTAssertEqual(inspect(), .absent)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        do {
            let writer = try open()
            XCTAssertEqual(writer.load(), .absent)
            try writer.replace(nil, with: initial)
            XCTAssertEqual(inspect(), .record(initial))
            XCTAssertThrowsError(try open()) { XCTAssertEqual($0 as? SessionJournal.Failure, .occupied) }
            XCTAssertEqual(writer.load(), .record(initial))
        }
        let reopened = try open()
        XCTAssertEqual(reopened.load(), .record(initial))
        var restored = initial
        restored.phase = .restoring
        try reopened.replace(initial, with: restored)
        XCTAssertEqual(inspect(), .record(restored))
        try reopened.replace(restored, with: nil)
        XCTAssertEqual(inspect(), .absent)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [SessionJournal.lockName])
    }

    func testStaleWriterCannotDeleteOrChangeAnotherSession() throws {
        let writer = try open()
        var active = initial
        active.phase = .active
        try writer.replace(nil, with: initial)
        try writer.replace(initial, with: active)
        let other = SessionReceipt(id: UUID(), target: 50, started: active.started, phase: .pending)
        XCTAssertThrowsError(try writer.replace(other, with: nil))
        XCTAssertThrowsError(try writer.replace(nil, with: other))
        XCTAssertThrowsError(try writer.replace(active, with: other))
        XCTAssertThrowsError(try writer.replace(initial, with: nil))
        XCTAssertEqual(inspect(), .record(active))
    }

    func testBadTargetsAndTimestampsAreRefused() throws {
        let writer = try open()
        for target in [0, 40, 45, 49, 51, 74, 76, 80, 100] {
            let r = SessionReceipt(id: UUID(), target: target, started: Date(), phase: .pending)
            XCTAssertThrowsError(try writer.replace(nil, with: r))
        }
        let r = SessionReceipt(id: UUID(), target: 50, started: Date(timeIntervalSince1970: .nan), phase: .pending)
        XCTAssertThrowsError(try writer.replace(nil, with: r))
        for target in stride(from: 50, through: 75, by: 5) {
            let r = SessionReceipt(id: UUID(), target: target, started: Date(), phase: .pending)
            try writer.replace(nil, with: r)
            XCTAssertEqual(inspect(), .record(r))
            try writer.replace(r, with: nil)
        }
    }

    func testInvalidDataIsNeverTreatedAsMissing() throws {
        let writer = try open()
        try writer.replace(nil, with: initial)
        let text = try String(contentsOf: receipt, encoding: .utf8)
        for bad in ["", "{", "{}", String(repeating: "0", count: 1025),
                    text.replacingOccurrences(of: "pending", with: "replayed"),
                    text.replacingOccurrences(of: "{", with: "{\"target\":50,"),
                    text.replacingOccurrences(of: "{", with: "{\"extra\":1,")] {
            try Data(bad.utf8).write(to: receipt)
            XCTAssertEqual(writer.load(), .invalid)
            XCTAssertEqual(inspect(), .invalid)
            XCTAssertThrowsError(try writer.replace(nil, with: initial))
            XCTAssertThrowsError(try writer.replace(initial, with: nil))
            XCTAssertEqual(try Data(contentsOf: receipt), Data(bad.utf8))
        }
    }

    func testUntrustedLinksAndPermissions() throws {
        let writer = try open()
        try writer.replace(nil, with: initial)
        let other = folder.appending(path: "other")
        try fm.moveItem(at: receipt, to: other)
        let original = try Data(contentsOf: other)
        try fm.createSymbolicLink(at: receipt, withDestinationURL: other)
        XCTAssertEqual(inspect(), .invalid)
        XCTAssertThrowsError(try writer.replace(initial, with: nil))
        try fm.removeItem(at: receipt)
        try fm.linkItem(at: other, to: receipt)
        XCTAssertEqual(inspect(), .invalid)
        XCTAssertThrowsError(try writer.replace(initial, with: nil))
        XCTAssertEqual(try Data(contentsOf: other), original)
        try fm.removeItem(at: other)
        XCTAssertEqual(inspect(), .record(initial))
        try fm.setAttributes([.posixPermissions: 0o664], ofItemAtPath: receipt.path)
        XCTAssertEqual(inspect(), .invalid)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: receipt.path)
        try fm.setAttributes([.posixPermissions: 0o775], ofItemAtPath: folder.path)
        XCTAssertEqual(inspect(), .invalid)
        XCTAssertThrowsError(try writer.replace(initial, with: nil))
    }

    func testUntrustedLockIsNeverFollowed() throws {
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try Data([42]).write(to: receipt)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receipt.path)
        try fm.createSymbolicLink(at: lock, withDestinationURL: receipt)
        XCTAssertThrowsError(try open())
        try fm.removeItem(at: lock)
        try fm.linkItem(at: receipt, to: lock)
        XCTAssertThrowsError(try open())
        XCTAssertEqual(try Data(contentsOf: receipt), Data([42]))
    }

    func testMovedLockStopsTheOriginalWriter() throws {
        let writer = try open()
        try writer.replace(nil, with: initial)
        try fm.moveItem(at: lock, to: folder.appending(path: "retired"))
        let newWriter = try open()
        XCTAssertEqual(writer.load(), .invalid)
        XCTAssertThrowsError(try writer.replace(initial, with: nil))
        XCTAssertEqual(newWriter.load(), .record(initial))
    }
}

extension SessionJournalTests {
    func testRecoveryResultDoesNotGrantControl() throws {
        let store=try open()
        try store.replace(nil,with:initial)
        try store.report(.check)
        XCTAssertEqual(inspect(),.record(initial))
        try store.replace(initial,with:nil)
        XCTAssertEqual(SessionJournal.lastResult(directory:folder.path,owner:geteuid())?.state,.check)
        try store.report(.restored)
        XCTAssertEqual(SessionJournal.lastResult(directory:folder.path,owner:geteuid())?.state,.restored)
        XCTAssertEqual(inspect(),.absent)
        let path=folder.appending(path:"last-result.json")
        try fm.removeItem(at:path)
        try fm.createSymbolicLink(at:path,withDestinationURL:lock)
        XCTAssertNil(SessionJournal.lastResult(directory:folder.path,owner:geteuid()))
    }
}
