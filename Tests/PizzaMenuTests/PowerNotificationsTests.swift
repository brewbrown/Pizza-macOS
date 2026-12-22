// SPDX-License-Identifier: MPL-2.0
import AppKit
import XCTest
@testable import PizzaMenu

final class PowerNotificationsTests: XCTestCase {
    @MainActor func testBackgroundEventsAreDeliveredOnMainInOrder() async {
        let center = NotificationCenter()
        let names = [ProcessInfo.thermalStateDidChangeNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification]
        var received = [Notification.Name]()
        let tokens = names.map { name in
            PowerNotifications.observe(name, in: center, beforeReturningOnMain: name == NSWorkspace.willSleepNotification) {
                MainActor.preconditionIsolated()
                XCTAssertTrue(Thread.isMainThread)
                received.append(name)
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInteractive).async {
                XCTAssertFalse(Thread.isMainThread)
                for _ in 0..<100 {
                    for name in names { center.post(name: name, object: nil) }
                }
                DispatchQueue.main.async { done.resume() }
            }
        }
        withExtendedLifetime(tokens) {
            XCTAssertEqual(received, Array(repeating: names, count: 100).flatMap { $0 })
        }
    }

    @MainActor func testSleepFinishesBeforeReturningOnMainAndCancellationStopsDelivery() {
        let center = NotificationCenter()
        var count = 0
        let token = PowerNotifications.observe(NSWorkspace.willSleepNotification, in: center,
                                               beforeReturningOnMain: true) { count += 1 }
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(count, 1)
        token.cancel()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(count, 1)
    }
}
