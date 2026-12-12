import AppKit
import SwiftUI

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Window = SwiftUI top bar + the plugin's own view, sized to whatever the plugin wants.
final class MainWindow: NSObject, NSWindowDelegate {
    static let barHeight: CGFloat = 52
    static let minWidth: CGFloat = 940
    static let placeholderSize = NSSize(width: 1100, height: 660)

    let window: NSWindow
    private let model: HostModel
    private let container = FlippedView()
    private let bar: NSHostingView<TopBar>
    private var placeholder: NSHostingView<PluginPlaceholder>?
    private var pluginView: NSView?
    private var observers: [NSObjectProtocol] = []
    private var sizeKVO: NSKeyValueObservation?
    private var laying = false

    init(model: HostModel) {
        self.model = model
        bar = NSHostingView(rootView: TopBar(model: model, meters: model.meters))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.placeholderSize),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()

        window.title = "HelixHost"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "bar")     // taller titlebar → traffic lights centred in our 52pt bar
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.055, green: 0.055, blue: 0.065, alpha: 1)
        window.isMovableByWindowBackground = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenNone]
        window.setFrameAutosaveName("HelixHostMain")

        container.wantsLayer = true
        window.contentView = container
        bar.safeAreaRegions = []
        container.addSubview(bar)

        let ph = NSHostingView(rootView: PluginPlaceholder(model: model))
        ph.safeAreaRegions = []
        ph.frame = NSRect(origin: NSPoint(x: 0, y: Self.barHeight), size: Self.placeholderSize)
        container.addSubview(ph)
        placeholder = ph

        relayout()
        if !window.setFrameUsingName("HelixHostMain") { window.center() }
        relayout()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func setPluginView(_ view: NSView?) {
        guard let view else { return }     // keep placeholder (shows the failure)
        placeholder?.removeFromSuperview()
        placeholder = nil
        pluginView = view
        view.autoresizingMask = []
        container.addSubview(view)

        view.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in self?.relayout() })
        if let vc = model.host.viewController {
            sizeKVO = vc.observe(\.preferredContentSize, options: [.new]) { [weak self] vc, _ in
                DispatchQueue.main.async {
                    let s = vc.preferredContentSize
                    if s.width > 10, s.height > 10, s != view.frame.size { view.setFrameSize(s) }
                    self?.relayout()
                }
            }
        }
        relayout()
        window.makeFirstResponder(view)
    }

    private func relayout() {
        guard !laying else { return }
        laying = true
        defer { laying = false }

        let content = pluginView?.frame.size ?? Self.placeholderSize
        let width = max(content.width, Self.minWidth)
        let size = NSSize(width: width, height: content.height + Self.barHeight)

        if window.contentView?.frame.size != size {
            let old = window.frame
            var f = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            f.origin = NSPoint(x: old.minX, y: old.maxY - f.height)
            window.setFrame(f, display: true)
        }
        bar.frame = NSRect(x: 0, y: 0, width: width, height: Self.barHeight)
        if let v = pluginView {
            v.setFrameOrigin(NSPoint(x: ((width - v.frame.width) / 2).rounded(), y: Self.barHeight))
        } else {
            placeholder?.frame = NSRect(x: 0, y: Self.barHeight, width: width, height: content.height)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }
}
