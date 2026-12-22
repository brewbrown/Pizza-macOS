// SPDX-License-Identifier: MPL-2.0
import Foundation

public enum TopUpRecovery {
    public static let journal = PizzaPaths.support.appending(path:"limit-session-v1.json")
    public static func allowed(level:Int, registration:PowerRegistration, full:FullRequest, modern:Bool) -> Bool {
        if full == .requested || (modern && full != .notObserved) { return false }
        switch registration {
        case .limit(let n): return level==n
        case .none: return level==100
        case .unknown: return !modern
        case .ambiguous: return false
        }
    }
    // Informational only. Never used for authorization or for setting a limit.
    public struct Notice: Codable {
        public enum State:String,Codable { case pending, restored, check, external }
        public let date:Date
        public let prior:Int
        public let state:State
        public var message:String {
            switch state {
            case .pending,.check: tr("1회 완충 복귀 미확인 · 시스템 설정에서 \(prior)% 한도를 확인하세요.")
            case .restored: tr("1회 완충 종료 후 \(prior)% 복귀를 확인했습니다.")
            case .external: tr("다른 곳에서 변경한 한도를 유지했습니다.")
            }
        }
        private static let file=journal.deletingLastPathComponent().appending(path:"return-result.json")
        public static func save(_ state:State, prior:Int) throws {
            let data=try JSONEncoder().encode(Self(date:Date(),prior:prior,state:state))
            try data.write(to:file,options:.atomic)
        }
        public static func last() -> Self? {
            guard let data=try? Data(contentsOf:file), data.count<1024,
                  let notice=try? JSONDecoder().decode(Self.self,from:data),
                  [80,85,90,95].contains(notice.prior) else { return nil }
            return notice
        }
    }
}
