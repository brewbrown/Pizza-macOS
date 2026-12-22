// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class MenuProcessLockTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testDuplicateCannotAcquireUntilOwnerExits() throws {
        let receipt = directory.appending(path: "limit-session-v1.json")
        let sentinel = Data("existing recovery record".utf8)
        try withExtendedLifetime(try MenuProcessLock(directory: directory)) {
            try sentinel.write(to: receipt)
            XCTAssertThrowsError(try MenuProcessLock(directory: directory)) { error in
                XCTAssertEqual(error as? MenuProcessLock.Failure, .occupied)
            }
        }
        XCTAssertNoThrow(try MenuProcessLock(directory: directory))
        XCTAssertEqual(try Data(contentsOf: receipt), sentinel)
    }

    func testLockWillNotFollowSymlinkOrOpenHardLink() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let lock = directory.appending(path: MenuProcessLock.filename)
        let target = directory.appending(path: "unrelated")
        let content = Data([1, 3, 5])
        try content.write(to: target)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try fm.createSymbolicLink(at: lock, withDestinationURL: target)
        XCTAssertThrowsError(try MenuProcessLock(directory: directory))
        try fm.removeItem(at: lock)
        try fm.linkItem(at: target, to: lock)
        XCTAssertThrowsError(try MenuProcessLock(directory: directory))
        XCTAssertEqual(try Data(contentsOf: target), content)
    }
}
