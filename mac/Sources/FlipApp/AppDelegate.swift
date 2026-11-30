import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Pannello senza bordi che riceve comunque la tastiera: Esc chiude, Tab e la rotella cambiano pagina.
final class WheelPanel: NSPanel {
    var model: WheelModel?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: close()                                                   // Esc
        case 48: event.modifierFlags.contains(.shift) ? model?.previousPage() : model?.nextPage() // Tab
        case 124, 125: model?.nextPage()                                   // → ↓
        case 123, 126: model?.previousPage()                               // ← ↑
        default: super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 2 || abs(event.scrollingDeltaX) > 2 else { return }
        guard event.phase == .began || event.phase == [] else { return }
        (event.scrollingDeltaY + event.scrollingDeltaX) < 0 ? model?.nextPage() : model?.previousPage()
    }

    // Un clic fuori dalla ruota la chiude, come su Windows.
    override func resignKey() {
        super.resignKey()
        if case .converting = model?.phase { return }
        close()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var dropWindow: NSWindow?
    private var wheelPanel: WheelPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "FLIP")
        let menu = NSMenu()
        menu.addItem(withTitle: "Mostra la finestra di FLIP", action: #selector(showDropWindow), keyEquivalent: "")
        menu.addItem(withTitle: "Converti file…", action: #selector(browse), keyEquivalent: "o")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Esci da FLIP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        showDropWindow()
    }

    /// File trascinati sull'icona nel Dock o aperti con "Apri con > FLIP" dal Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        showWheel(for: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDropWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func showDropWindow() {
        if dropWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                  styleMask: [.titled, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "FLIP"
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: DropZoneView(
                onFiles: { [weak self] urls in Task { @MainActor in self?.showWheel(for: urls) } },
                onBrowse: { [weak self] in self?.browse() }))
            window.setFrameAutosaveName("FlipDropWindow")
            if !window.setFrameUsingName("FlipDropWindow") { window.center() }
            dropWindow = window
        }
        dropWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func browse() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Scegli i file da convertire"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        showWheel(for: panel.urls)
    }

    /// Apre la ruota centrata sul puntatore, dentro lo schermo in cui si trova.
    func showWheel(for urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        wheelPanel?.close()

        let model = WheelModel(files: files)
        let side = WheelGeometry.size + 20
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        var frame = NSRect(x: mouse.x - side / 2, y: mouse.y - side / 2, width: side, height: side)
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - side)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - side)
        }

        let panel = WheelPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.model = model
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: WheelView(model: model))
        model.onClose = { [weak panel] in panel?.close() }
        wheelPanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        Task { await model.load() }
    }
}
