// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The menu balances its three graphs. Only the dashboard needs a tall level axis.
enum ChartSizing {
    static let axisWidth: CGFloat = 48
    static let spacing: CGFloat = 6
    static let rowHeader: CGFloat = 17 + spacing
    static let timeHeight: CGFloat = 14
    static let inset: CGFloat = 7

    static func menuHeight(screenHeight: CGFloat) -> CGFloat {
        min(291, max(265, screenHeight - 312))
    }

    static func height(for mode: PlotMode, count: Int, available: CGFloat) -> CGFloat {
        let remaining = max(0,available - timeHeight - CGFloat(count) * (rowHeader + spacing))
        guard count > 1 else { return remaining }
        if count == 3 {
            let level = min(80, remaining / 2)
            return mode == .level ? level : (remaining-level)/2
        }
        let others = CGFloat(count - 1)
        let preferred = max(146,remaining / CGFloat(count) * 1.25)
        let level = min(preferred,max(remaining / CGFloat(count),remaining - others * 50))
        return mode == .level ? level : (remaining - level) / others
    }

    /// Shared by grid and labels. The menu ticks are deliberately not equidistant.
    static func tickFractions(for mode: PlotMode, menu: Bool, height: CGFloat) -> [Double] {
        if menu && mode == .level { return [0,0.2,0.5,0.7,1] }
        let steps = mode == .level && height >= 144 ? 10 : (!menu && height >= 70 ? 4 : 2)
        return (0...steps).map { Double($0)/Double(steps) }
    }

    static func y(_ fractionFromTop: CGFloat, height: CGFloat) -> CGFloat {
        inset + max(0,height - 2 * inset) * fractionFromTop
    }
}
