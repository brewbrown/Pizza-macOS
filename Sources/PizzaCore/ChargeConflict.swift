// SPDX-License-Identifier: MPL-2.0
import AppKit

@MainActor public enum ChargeConflict {
    public static func detect(otherCopy:(NSRunningApplication)->Bool) -> String? {
        let matches = Set(["aldente","batfi","energiza","chargeberry","chargectl","chargeplan",
                           "battery toolkit","stasis","thorion","battopt","cellkeep","opendente",
                           "battery","batt","charge control","batterykit","macbookbatterymonitor","juicy","liwu","chargewatch","ampere","battery limit"])
        for app in NSWorkspace.shared.runningApplications {
            if otherCopy(app) { return tr("다른 Pizza") }
            let name = app.localizedName ?? ""
            if app.bundleIdentifier == "com.apphousekitchen.aldente-pro" ||
                matches.contains(name.lowercased()) { return name.isEmpty ? "AlDente" : name }
        }
        for (name, label) in [("batt", "batt"), ("com.charlie0129.batt", "batt"),
                              ("com.wixe.chargeplan.daemon","ChargePlan")] {
            if FileManager.default.fileExists(atPath:"/Library/LaunchDaemons/\(name).plist") {
                return label + tr(" 서비스")
            }
        }
        return nil
    }
}
