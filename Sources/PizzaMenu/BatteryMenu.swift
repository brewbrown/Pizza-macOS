// SPDX-License-Identifier: MPL-2.0
import PizzaCore
import AppKit
import SwiftUI
import Combine

enum MenuPlacement {
    static func frame(size: CGSize, topLeft: CGPoint, visible: CGRect) -> CGRect {
        let x = max(visible.minX, min(topLeft.x, visible.maxX - size.width))
        let top = min(visible.maxY, max(topLeft.y, visible.minY + size.height))
        return CGRect(x:x, y:top - size.height, width:size.width, height:size.height)
    }
}

// Only the title and its adjacent empty space initiate a window drag.
struct MenuDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor:.openHand) }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with:event) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class BatteryMenu: NSObject, NSWindowDelegate {
    private let model: Model
    private let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
    private let panel = MenuPanel(contentRect:.zero, styleMask:[.borderless,.nonactivatingPanel],
                                  backing:.buffered, defer:true)
    private var dashboard: NSWindow?
    private var observation: AnyCancellable?
    private var outsideClick: Any?
    private var localClick: Any?
    private var detached = false
    private var previousValue = ""
    private var previousWarning: Bool?

    init(model: Model) {
        self.model = model
        super.init()
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.setAccessibilityLabel(tr("Pizza 배터리 메뉴"))
        updateStatus()
        // Read the completed set of published changes once per run loop turn.
        observation = model.objectWillChange
            .debounce(for: .milliseconds(20), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatus() }
        panel.delegate = self
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        panel.animationBehavior = .none
    }

    private func updateStatus() {
        guard let button = item.button else { return }
        let issue = model.menuBarWarning
        let warning = issue != nil
        if previousWarning != warning {
            previousWarning = warning
            button.title = ""
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.image = warning ? PizzaMenuIcon.warning : PizzaMenuIcon.normal
        }
        let live = model.live
        let details = "\(live.percent) · \(live.mode) · \(live.temperature)"
        let value = issue.map { tr("경고 · \($0)\n") + details } ?? model.applyingLimit.map { $0+"\n"+details } ?? details
        if previousValue != value {
            previousValue = value
            button.setAccessibilityValue(value)
            button.toolTip = value
        }
    }

    @objc private func toggle() {
        if panel.isVisible { hide(); return }
        showCompact()
    }

    private func returnToCompact() {
        showCompact()
        // Keep the dashboard available if the status item has no screen.
        if panel.isVisible { dashboard?.orderOut(nil) }
    }

    private func showCompact() {
        if panel.isVisible { panel.makeKeyAndOrderFront(nil); return }
        guard let button = item.button, let bar = button.window,
              let screen = bar.screen ?? NSScreen.main else { return }
        let anchor = bar.convertToScreen(button.convert(button.bounds,to:nil))
        detached = false
        model.menuVisible = true
        model.refreshDesk()
        let content = QuickPanel(m:model,screenHeight:screen.visibleFrame.height,show:{ [weak self] in self?.showDashboard($0) },
                                 close:{ [weak self] in self?.hide() })
            .environment(\.locale, PizzaLanguage.displayLocale)
            .onGeometryChange(for:CGSize.self,of:{ $0.size }) { [weak self] size in
                self?.resize(size)
            }
        let host = NSHostingView(rootView:content)
        let size = host.fittingSize
        host.sizingOptions = []
        let point = CGPoint(x:anchor.midX - size.width/2,y:anchor.minY - 4)
        let frame = MenuPlacement.frame(size:size,topLeft:point,visible:screen.visibleFrame)
        panel.setFrame(frame,display:false)
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] _ in
            self?.dismissIfAttached()
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] event in
            if let self, let window = event.window, window === self.dashboard { self.dismissIfAttached() }
            return event
        }
    }

    private func resize(_ size: CGSize) {
        guard panel.isVisible, let screen = panel.screen, size != panel.frame.size else { return }
        let old = panel.frame
        let point = CGPoint(x:old.minX,y:old.maxY)
        panel.setFrame(MenuPlacement.frame(size:size,topLeft:point,visible:screen.visibleFrame),display:true)
    }

    func windowWillMove(_ notification: Notification) { detached = true }

    private func dismissIfAttached() {
        if !detached { hide() }
    }

    private func hide() {
        guard panel.isVisible else { return }
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        if let localClick { NSEvent.removeMonitor(localClick); self.localClick = nil }
        panel.orderOut(nil)
        panel.contentView = nil
        model.draggingLimit = false
        model.menuVisible = false
        model.scheduleRefresh()
    }

    func showDashboard(_ tab:Int) {
        model.tab = tab
        hide()
        if dashboard == nil {
            let controller = NSHostingController(rootView:Panel(m:model,showCompact:{ [weak self] in
                self?.returnToCompact()
            }).environment(\.locale, PizzaLanguage.displayLocale))
            let window = NSWindow(contentViewController:controller)
            window.title = "Pizza"
            window.styleMask = [.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = false
            window.isOpaque = false
            window.backgroundColor = .clear
            let available = NSScreen.main?.visibleFrame.size ?? CGSize(width:1024,height:768)
            let size = CGSize(width:min(754,available.width),height:min(658,available.height))
            window.contentMinSize = CGSize(width:min(size.width,696),height:min(size.height,590))
            window.setContentSize(size)
            window.isReleasedWhenClosed = false
            window.center()
            dashboard = window
        } else if dashboard?.isVisible == true {
            model.refresh()
        }
        NSApp.activate(ignoringOtherApps:true)
        dashboard?.makeKeyAndOrderFront(nil)
    }
}
