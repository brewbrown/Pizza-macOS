<!-- SPDX-License-Identifier: MPL-2.0 -->
# Pizza 0.9.38의 코드 출처와 참고 자료

[English](REFERENCES.md) · **한국어** · [프로젝트 소개](README.ko.md)

## 소스에 포함된 구성 요소

| 구성 요소 | 구현 위치와 역할 |
| --- | --- |
| 화면과 기록 | [PizzaMenu](Sources/PizzaMenu)의 SwiftUI·AppKit 화면과 [History.swift](Sources/PizzaCore/History.swift)의 로컬 측정 기록 |
| 배터리와 전력 | [Reader.swift](Sources/PizzaCore/Reader.swift)의 IOKit 측정값 해석과 [Registration.swift](Sources/PizzaCore/Registration.swift)의 전원 정책 조회 |
| 한도 제어 | [PizzaPower.m](Native/PizzaPower.m)에서 시스템의 비공개 PowerUI 인터페이스를 호출합니다. [SessionIO.m](Native/SessionIO.m)은 낮은 한도를 위한 관리자 경로를 포함합니다. |
| 복구 | [SessionEngine.swift](Sources/PizzaCore/SessionEngine.swift)에서 상태 전환을 결정하고 [SessionJournal.swift](Sources/PizzaCore/SessionJournal.swift)에서 복구에 필요한 기록을 처리합니다. |
| 아이콘 | 프로젝트에서 생성한 피자 조각 이미지를 바탕으로 [PizzaSlice.png](Resources/PizzaSlice.png)를 준비했습니다. [아이콘 빌드 스크립트](Scripts/make-pizza-icons.swift)가 앱에서 사용할 크기별 리소스를 만듭니다. 메뉴 막대의 기본·경고 그림은 [PizzaMenuIcon.swift](Sources/PizzaMenu/PizzaMenuIcon.swift)에서 직접 그립니다. |

[Swift 패키지 정의](Package.swift)는 저장소 안의 타깃만 참조합니다. 별도로 내려받는 Swift 패키지는 없습니다. 네이티브 빌드에는 Swift, Objective-C, C와 macOS SDK가 필요합니다. Apple의 프레임워크 바이너리는 배포 파일에 포함하지 않습니다.

[상세 보기](Screenshots/overview.png)와 [메뉴 막대](Screenshots/menu.png)는 가상 측정값으로 렌더링한 SwiftUI 화면입니다. 실제 충전 세션이나 개인 기록은 사용하지 않았습니다.

## 설계와 검증에 참고한 공개 자료

| 자료 | 검토한 내용 | Pizza에 반영한 점 |
| --- | --- | --- |
| [Apple의 충전 한도 안내](https://support.apple.com/ko-kr/102338) | macOS 기본 충전 한도와 잔량 추정 보정 | 목표 잔량과 현재 잔량을 구분하고, 충전 한도 초과만으로 제어 실패를 단정하지 않습니다. |
| [Ampere의 복구 기록](https://github.com/az-code-lab/ampere/blob/8a9c542a9a2bc079e990d40b56f6978bb4714eeb/Sources/SMCWriter/main.swift#L456-L502)과 [종료 감시](https://github.com/az-code-lab/ampere/blob/8a9c542a9a2bc079e990d40b56f6978bb4714eeb/Sources/SMCWriter/main.swift#L713-L748) | 한도를 변경하기 전의 상태 보존과 앱 외부의 복구 책임 | 변경 전에 복구 기록을 확인하고, 앱 종료 시 별도 도우미가 복원 조건을 검사합니다. |
| [Chargectl의 제어 상태 확인](https://github.com/tyldra/chargectl/blob/b418ac603ab3fba2c9ec911cd0ea70d36b302e22/Daemon/ChargeController.swift#L209-L256)과 [지원 여부 검사](https://github.com/tyldra/chargectl/blob/b418ac603ab3fba2c9ec911cd0ea70d36b302e22/Daemon/MacOSChargeLimit.swift#L57-L83) | 센서 오류, 외부 정책 변경, 운영체제별 지원 차이 | 상태가 불확실하면 새 변경을 보류하고 외부에서 바꾼 한도를 보호합니다. |
| [ChargePlan](https://github.com/wixe/chargeplan)과 [batt의 macOS 27 논의](https://github.com/charlie0129/batt/pull/166) | 낮은 한도 요청이 거절되는 사례와 OS별 동작 차이 | 80% 미만의 제어를 실험 기능으로 구분하고 요청 뒤 시스템 상태를 다시 확인합니다. |
| [AlDente의 공개 이슈 1846](https://github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring/issues/1846) | 배터리 보정 도중 한도를 넘는 충전 사례 | 시스템에 등록된 값과 실제 충전 상태를 구분합니다. |

복구 기능의 설계 기록에는 Ampere와 Chargectl의 소스와 테스트를 검토했고 해당 구현을 복사하지 않았다고 명시돼 있습니다. 이번 소스에서 위 프로젝트를 직접 빌드하거나 연결하는 의존성, 함께 배포하는 외부 앱이나 도우미는 확인되지 않았습니다. 과거 모든 코드의 작성 경위를 줄 단위로 대조한 결과는 아닙니다.

다른 프로젝트의 실험 결과는 해당 프로젝트에서 관찰한 사례입니다. Pizza 0.9.38의 실기 검증 범위는 [빌드와 검증](README.ko.md#빌드와-검증)을 참고하세요.

## 라이선스

이 저장소의 Pizza 0.9.38 소스 코드에는 [MPL 2.0](LICENSE)을 적용합니다. [아이콘 생성 코드](Scripts/make-pizza-icons.swift)도 포함됩니다. 피자 조각 그림과 앱 아이콘, 메뉴 막대 로고에는 [별도 정책](BRAND.md#pizza-이름과-아이콘-사용-정책)이 적용됩니다.

위 링크는 개발 과정에서 검토한 자료입니다. 외부 프로젝트의 코드, 문서, 상표와 이미지는 각각의 원본에 명시된 이용 조건을 따릅니다. 이 저장소의 라이선스는 해당 자료에 대한 권한을 부여하지 않습니다.
