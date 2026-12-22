// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

struct DeskView: View {
    @ObservedObject var m: Model
    private var d: DeskSession { m.desk }
    private var regText: String {
        switch m.registration {
        case .unknown: return m.registeredAt == nil ? tr("조회 전") : tr("미확인")
        case .none: return tr("등록 없음")
        case .limit(let n): return "\(n)%"
        case .ambiguous: return tr("복수 정책")
        }
    }
    private var regNote: String? {
        guard let registeredAt = m.registeredAt, let r = m.reading, m.connected,
              m.sample?.onAC == true, r.systemLimit < 100 else { return nil }
        let when = registeredAt.pizzaFormatted(date:.omitted,time:.shortened)
        switch m.registration {
        case .limit(let n) where n != r.systemLimit:
            return tr("\(when) 등록값과 수동 한도가 다릅니다. 자동으로 덮어쓰지 않습니다.")
        case .none: return tr("\(when) 전원 서비스에 등록된 한도가 없습니다. 실제 충전 상태를 확인하세요.")
        case .ambiguous: return tr("전원 관리 정책이 여러 개입니다. 수동 한도 적용 여부는 미확인입니다.")
        default: return nil
        }
    }
    private func duration(_ seconds:Double) -> String {
        guard seconds >= 0, seconds.isFinite else { return "—" }
        let t = Int(seconds)
        if t < 60 { return tr("\(t)초") }
        if t < 3600 { return tr("\(t/60)분") }
        return tr("\(t/3600)시간 \(t%3600/60)분")
    }
    private func metric(_ name:String, _ text:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(.callout, design:.rounded).weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.78)
        }.frame(maxWidth:.infinity,alignment:.leading)
        .accessibilityElement(children:.combine)
    }
    private var fullDetail:String {
        if m.fullRequest == .requested {
            return tr("macOS가 일시 완충을 요청해 새 한도 적용을 보류합니다. 100%에 도달한 뒤에도 한동안 요청이 남아 있을 수 있습니다.")
        }
        if m.fullRequest == .unknown {
            return tr("일시 완충 요청 여부를 확인할 수 없습니다. Pizza는 잔량계 보정을 위해 강제로 방전하지 않습니다.")
        }
        return tr("macOS가 잔량 추정을 위해 가끔 100%까지 충전할 수 있습니다. 완충 관측만으로 보정 성공을 판단할 수 없습니다.")
    }
    private var flowPower: String {
        guard d.flow != .missing, d.flow != .conflict, let n = m.sample?.batteryWatts else { return "—" }
        return String(format:"%.1f W", n)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Label(tr("어댑터 사용 현황"),systemImage:"powerplug.fill").font(.headline)
                Spacer()
                Text(tr("이번 실행")).font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:9) {
                HStack(alignment:.firstTextBaseline) {
                    Text(flowPower).font(.system(size:24,weight:.semibold,design:.rounded))
                        .foregroundStyle(.teal).monospacedDigit()
                    Text(tr("배터리 전력")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let n = d.idlePercent {
                        Text(tr("0 mA 비율 \(n)%")).font(.callout.weight(.medium)).monospacedDigit()
                    } else {
                        Text(tr("전류 관측 중")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(d.explanation).font(.callout).fixedSize(horizontal:false,vertical:true)
                if d.acSeconds > 0 {
                    GeometryReader { geometry in
                        HStack(spacing:0) {
                            Color.teal.frame(width:geometry.size.width * d.idleSeconds / d.acSeconds)
                            Color.orange.frame(width:geometry.size.width * d.chargeSeconds / d.acSeconds)
                            Color.secondary.opacity(0.2)
                        }.clipShape(Capsule())
                    }.frame(height:5).accessibilityHidden(true)
                }
                HStack(spacing:7) {
                    metric(tr("외부 전원"),duration(d.acSeconds))
                    metric("0 mA",duration(d.idleSeconds))
                    metric(tr("충전 중"),duration(d.chargeSeconds))
                    metric(tr("기타·전환"),duration(d.unclassifiedSeconds))
                }
            }.padding(12).background(.teal.opacity(0.085),in:RoundedRectangle(cornerRadius:12))
            HStack(spacing:7) {
                metric(tr("60~69% 체류"),duration(d.sixtiesSeconds))
                metric(tr("80% 초과"),duration(d.highSeconds))
                metric(tr("충전 시작"),tr("\(d.startCount)회"))
                metric(tr("전원 서비스"),regText)
            }
            if let regNote {
                Text(regNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                Label(tr("잔량계 보정"),systemImage:"battery.100percent").font(.headline)
                Spacer()
                Text(tr("일시 완충  ") + m.fullRequest.label)
                    .font(.callout).foregroundStyle(m.fullRequest == .requested ? Color.orange : Color.secondary)
            }
            Text(fullDetail).font(.callout).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text(PanelNotice.lastFullCharge(m.lastFull))
                    .foregroundStyle(.secondary)
                Spacer()
            }.font(.caption)
            Text(tr("외부 전원에서 두 측정값이 일치한 구간만 분류합니다. 절전과 긴 공백은 제외합니다. 충전 시작은 0 mA에서 충전 중으로 바뀐 횟수입니다."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}
