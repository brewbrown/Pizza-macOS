// SPDX-License-Identifier: MPL-2.0
import Foundation
import Combine

enum PowerNotifications {
    /// A publisher can enter its sink on the posting thread. In Swift 6 the
    /// isolation check precedes even the first line of a MainActor closure.
    static func observe(_ name: Notification.Name, in center: NotificationCenter,
                        beforeReturningOnMain: Bool = false,
                        perform: @escaping @MainActor @Sendable () -> Void) -> AnyCancellable {
        center.publisher(for: name).sink { @Sendable _ in
            if beforeReturningOnMain && Thread.isMainThread {
                // Finish the sleep edge before a main-thread sleep notification returns.
                MainActor.assumeIsolated { perform() }
            } else {
                DispatchQueue.main.async { perform() }
            }
        }
    }
}
