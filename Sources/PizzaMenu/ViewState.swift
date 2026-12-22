// SPDX-License-Identifier: MPL-2.0
import SwiftUI

// Use the property wrapper directly, including on SDKs where the shorthand
// @State resolves to a compiler plugin unavailable to the standalone build.
typealias ViewState<Value> = SwiftUI.State<Value>

/// A compact segmented control with the same hit area for each choice.
struct PizzaSegments<Value:Hashable>:View {
    let title:String
    let values:[Value]
    @Binding var selected:Value
    var height:CGFloat=26
    let label:(Value)->String
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        HStack(spacing:1) {
            ForEach(values,id:\.self) { value in
                let on=value==selected
                Button { selected=value } label:{
                    Text(label(value)).font(.system(size:12,weight:on ? .semibold:.medium))
                        .lineLimit(1).minimumScaleFactor(0.81)
                        .foregroundStyle(on ? Color.primary:Color.secondary)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .contentShape(Capsule())
                        .background {
                            if on {
                                Capsule().fill(Color.white.opacity(scheme == .dark ? 0.2:0.96))
                                    .shadow(color:Color.black.opacity(0.05),radius:1,y:1)
                            }
                        }
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected:[])
            }
        }.padding(2).frame(height:height)
        .background(Color.black.opacity(scheme == .dark ? 0.16:0.07),in:Capsule())
        .accessibilityElement(children:.contain).accessibilityLabel(title)
    }
}

struct PizzaPill:ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(.system(size:12,weight:.medium)).padding(.horizontal,9).frame(height:27)
            .background(Color.white.opacity(scheme == .dark ? 0.14:0.81),in:Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.13:0.5)))
            .opacity(!enabled ? 0.48:configuration.isPressed ? 0.64:1)
    }
}
