// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import PizzaCore

struct ChargeGuideView:View {
    @ObservedObject var m:Model
    private func item(_ range:String,_ title:String,_ note:String,_ highlighted:Bool) -> some View {
        HStack(alignment:.top,spacing:14) {
            Text(range).font(.system(size:17,weight:.semibold,design:.rounded)).monospacedDigit()
                .foregroundStyle(highlighted ? Color.teal : Color.primary).frame(width:90,alignment:.leading)
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.headline)
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            if highlighted { Text(tr("선택됨")).font(.caption.bold()).foregroundStyle(.teal) }
        }.padding(10).background(highlighted ? Color.teal.opacity(0.11) : Color.secondary.opacity(0.05),
                                  in:RoundedRectangle(cornerRadius:11))
    }
    var body:some View {
        let value=m.selectedUpper
        VStack(alignment:.leading,spacing:9) {
            item("50%",tr("주로 어댑터를 연결할 때"),tr("도우미가 필요합니다. 잔량이 높으면 전원을 연결해도 방전될 수 있습니다."),value == 50)
            item("55–75%",tr("여유 잔량을 늘릴 때"),tr("50%와 마찬가지로 도우미가 필요한 실험 기능입니다. 승인 후 5% 단위로 선택할 수 있습니다."),(55...75).contains(value))
            item("80%",tr("책상과 외출을 오갈 때"),tr("macOS에서 직접 선택할 수 있는 가장 낮은 한도입니다."),value == 80)
            item("85–95%",tr("전원 없이 오래 쓰는 날"),tr("외출할 때 쓸 수 있는 잔량을 더 확보합니다."),(85...95).contains(value))
            item("100%",tr("여행이나 긴 외출 전"),tr("이번에만 완충하려면 상세 보기의 1회 완충을 누르세요."),value == 100)
        }
    }
}
