// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin

/// Compatibility boundary for 0.9.36 and earlier. Never adopt an active session,
/// client approval, login item or charge request from the previous namespace.
public enum Legacy036 {
    public enum TransitionError: Error { case unfinished, incompatible, alreadyImported }
    static let sessionDirectory = "/private/var/db/local.pasta.session"
    private static let support = URL.applicationSupportDirectory.appending(path: "Pasta", directoryHint: .isDirectory)
    static let shortcutPrefix = "Pasta Limit "
    public static let auto50Binary = sessionDirectory + "/PizzaAuto50"
    private static let nativeID = "local.pasta.battery.native"
    private static let previewID = "local.pasta.battery.preview"

    public static func matches(bundleID: String?, executable: String?) -> Bool {
        bundleID == nativeID || bundleID == previewID || executable == "PastaMenu"
    }

    public static var sessionIsClear: Bool {
        SessionJournal.inspect(directory: sessionDirectory, owner: 0) == .absent
    }

    // Serialize with any older command-line worker using the pre-existing lock.
    // No previous directory, ticket, receipt or lock is created by this check.
    static func reserveController(in directory: String, owner: uid_t) throws -> Int32? {
        let path = directory + "/" + SessionJournal.lockName
        let fd = Darwin.open(path, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw SessionJournal.Failure.occupied
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_nlink == 1,
              info.st_mode == (S_IFREG | 0o600) else {
            Darwin.close(fd)
            throw SessionJournal.Failure.invalid
        }
        return fd
    }

    private static func missing(_ path: URL) throws -> Bool {
        var s = stat()
        if lstat(path.path, &s) == 0 { return false }
        guard errno == ENOENT else { throw TransitionError.incompatible }
        return true
    }

    public static func reservePreviousMenu() throws -> MenuProcessLock? {
        try reservePreviousMenu(at: support)
    }

    static func reservePreviousMenu(at directory: URL) throws -> MenuProcessLock? {
        if try missing(directory) { return nil }
        // Reuse the previous lease so an older app cannot start a second controller.
        let lease = try MenuProcessLock(directory: directory)
        guard try missing(directory.appending(path: "limit-session-v1.json")) else {
            throw TransitionError.unfinished
        }
        return lease
    }

    /// Explicit first-run import only, while holding both menu leases.
    public static func importPreferences() throws {
        let prefs = UserDefaults.standard
        guard let current = Bundle.main.bundleIdentifier,
              current == PizzaPaths.nativeID || current == PizzaPaths.previewID,
              sessionIsClear, SessionJournal.inspect() == .absent,
              try missing(TopUpRecovery.journal), try missing(support.appending(path: "limit-session-v1.json"))
        else { throw TransitionError.unfinished }
        let previous = current == PizzaPaths.nativeID ? nativeID : previewID
        guard let source = prefs.persistentDomain(forName: previous) else { throw TransitionError.incompatible }
        let settings = try preferences(from: source, existing: prefs.persistentDomain(forName: current) ?? [:])
        for (key, value) in settings { prefs.set(value, forKey: key) }
    }

    static func preferences(from source: [String: Any], existing: [String: Any]) throws -> [String: Any] {
        guard existing["didImport036"] == nil else { throw TransitionError.alreadyImported }
        var result: [String: Any] = [:]
        if let n = source["pizzaAppearance"] as? Int, (0...2).contains(n) { result["pizzaAppearance"] = n }
        if let b = source["pizzaDarkPopover"] as? Bool { result["pizzaDarkPopover"] = b }
        if let n = source["pizzaThreshold"] as? Int, n == 0 || ((20...90).contains(n) && n.isMultiple(of: 5)) {
            result["pizzaThreshold"] = n
        }
        if let n = source["topUpHours"] as? Int, (1...3).contains(n) { result["topUpHours"] = n }
        result = result.filter { existing[$0.key] == nil }
        guard !result.isEmpty else { throw TransitionError.incompatible }
        result["didImport036"] = true
        return result
    }
}
