// SPDX-License-Identifier: MPL-2.0
import Foundation
import PizzaCore

/// Compact surfaces share the same detail text as tooltips and VoiceOver.
struct PanelNotice: Sendable {
    let detail: String
    let summary: String

    init(_ detail: String, summary: String? = nil) {
        self.detail = detail
        self.summary = summary ?? detail
    }

    init(warning: ObservationWarning) {
        detail = warning.title
        summary = switch warning {
        case .critical: tr("시스템 과열 위험 · 무거운 작업을 중단하고 Mac을 식히세요.")
        case .serious: tr("시스템 온도 높음 · 작업을 줄이고 통풍을 확인하세요.")
        case .warmPack: tr("배터리 추정 온도 40°C 이상 5분 지속 · 통풍과 부하 확인")
        case .undercharge: tr("목표보다 10%p 이상 낮고 충전 미확인 · 전원과 한도 확인")
        case .limit: tr("5분째 목표와 측정값이 다릅니다 · 충전 한도 확인")
        case .telemetry: tr("배터리 또는 한도 정보 5분째 미확인 · 측정값 확인")
        case .log: tr("기록 저장 실패 · 디스크 공간과 쓰기 권한 확인")
        }
    }

    static let diagnostics = PanelNotice(tr("진단 로그는 측정 시각, 배터리 잔량, 온도, 전류, 충전 상태 등을 이 Mac에 별도로 저장합니다."),
                                         summary: tr("배터리 기록을 끄거나 삭제해도 진단 로그는 계속 저장되며 자동으로 삭제되지 않습니다."))

    static let retention = PanelNotice(tr("이 Mac에만 저장  ·  상세 7일  ·  일별 요약 90일"),
                                       summary: tr("이 Mac에만 저장 · 상세 7일 · 일별 요약 90일"))

    static func lastFullCharge(_ date: Date?) -> String {
        guard let date else { return tr("최근 완충 기록 없음") }
        return tr("최근 완충 관측  ") + date.pizzaFormatted(date:.abbreviated,time:.shortened)
    }

    static func unsupportedLimit(_ requirement: String) -> PanelNotice {
        PanelNotice(requirement + tr(" macOS 배터리 설정에서 한도를 확인하세요."),
                    summary: tr("50~75% 제어 미지원 · 배터리 설정 확인"))
    }

    static func flow(_ title: String, unconfirmed: Bool) -> PanelNotice {
        PanelNotice(title, summary: unconfirmed ? tr("충전 미확인") : nil)
    }
}
