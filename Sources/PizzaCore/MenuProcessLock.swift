// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation

/// One lease per user, shared by all app builds. Separate from transaction locks.
public final class MenuProcessLock {
    public enum Failure: Error { case occupied, unavailable }
    static let filename = "menu-instance.lock"
    private let descriptor: Int32

    public init(directory: URL) throws {
        guard directory.isFileURL else { throw Failure.unavailable }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw Failure.unavailable }
        let parent = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Failure.unavailable }
        defer { Darwin.close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0 else { throw Failure.unavailable }
        let flags = O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.openat(parent, Self.filename, flags, mode_t(0o600))
        guard fd >= 0 else { throw errno == EWOULDBLOCK ? Failure.occupied : Failure.unavailable }
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o170000 == 0o100000, info.st_mode & 0o077 == 0 else {
            Darwin.close(fd)
            throw Failure.unavailable
        }
        descriptor = fd
    }

    // Keep the stable inode. The kernel releases the lock even on a crash.
    deinit { Darwin.close(descriptor) }
}
