// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin
import PizzaCore

enum Auto50 {
    static let label = "local.pizza.auto50"
    static let plist = "/Library/LaunchDaemons/" + label + ".plist"
    static let binary = Legacy036.auto50Binary
    static func launch(_ args:[String]) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath:"/bin/launchctl")
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    static func remove() throws {
        let fm = FileManager.default
        let store = try SessionJournal()
        defer { withExtendedLifetime(store) {} }
        guard fm.fileExists(atPath:plist) else { print(tr("등록된 도우미가 없습니다.")); return }
        if try launch(["print","system/"+label]) {
            guard try launch(["bootout","system/"+label]) else { throw SessionJournal.Failure.occupied }
        }
        try fm.removeItem(atPath:plist)
        if fm.fileExists(atPath:binary) { try fm.removeItem(atPath:binary) }
        print(tr("자동 재적용 도우미 제거 완료 · 현재 한도는 그대로입니다."))
    }
}
