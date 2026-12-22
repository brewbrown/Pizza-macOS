// SPDX-License-Identifier: MPL-2.0
/// A selection is an observation target. These notes carry no permission to write.
public struct ChargeGuide: Equatable, Sendable {
    public let title:String
    public let note:String
    public let source:Source
    public enum Source:Sendable { case keil, majherova, apple, usage }
    private init(_ title:String, _ note:String, _ source:Source) {
        self.title = title
        self.note = note
        self.source = source
    }

    public static func entry(_ percent:Int) -> ChargeGuide? {
        switch percent {
        case 50: .init(tr("보존 우선"),tr("한 보관 실험에서 40%와 50%의 용량 감소는 비슷했습니다."),.keil)
        case 55: .init(tr("상시 연결"),tr("일부 셀은 55%에서 60%보다 용량이 덜 줄었습니다."),.keil)
        case 60: .init(tr("보존과 이동"),tr("55%보다 여유가 5%p 늘지만 일부 셀은 열화가 빨라졌습니다."),.keil)
        case 65: .init(tr("이동 여유"),tr("55%보다 잔량이 10%p 더 남습니다. 수명 이점은 미확인입니다."),.usage)
        case 70: .init(tr("높은 잔량"),tr("다른 셀 연구에서 60%보다 70%의 용량 감소가 컸습니다."),.majherova)
        case 75: .init(tr("기본 범위 직전"),tr("80%와 5%p 차이지만 macOS 기본 설정에는 없습니다."),.apple)
        case 80: .init(tr("기본 최저 한도"),tr("계속 연결해 쓸 때 macOS에서 고를 수 있는 가장 낮은 한도입니다."),.apple)
        case 85: .init(tr("짧은 외출"),tr("기본 최저 한도보다 5%p 더 충전할 수 있습니다."),.usage)
        case 90: .init(tr("이동이 많은 날"),tr("80%보다 10%p 더 확보하면서 완충은 피할 수 있습니다."),.usage)
        case 95: .init(tr("긴 외출"),tr("완충에 가까워 외출 직전에 쓰기 좋습니다."),.usage)
        case 100: .init(tr("완전 충전"),tr("한 번만 필요하다면 ‘완충·복원’에서 1회 완충을 쓰세요."),.apple)
        default: nil
        }
    }
}
