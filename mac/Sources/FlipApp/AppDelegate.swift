import AppKit
import ApplicationServices
import SwiftUI

/// Pannello senza bordi e senza ombra: si vede solo la ruota. Riceve comunque la tastiera.
final class WheelPanel: NSPanel {
    var model: WheelModel?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53: close()                                    // Esc
        case 124: model.step(1)                             // →
        case 123: model.step(-1)                            // ←
        case 125: model.stepChild(1)                        // ↓
        case 126: model.stepChild(-1)                       // ↑
        case 48: model.step(event.modifierFlags.contains(.shift) ? -1 : 1) // Tab
        case 36, 76: model.activate()                       // Invio
        default: super.keyDown(with: event)
        }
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
    private var dragWatch: Timer?
    private let dragKey = DragKeyMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "FLIP")
        let menu = NSMenu()
        menu.addItem(withTitle: "Mostra la finestra di FLIP", action: #selector(showDropWindow), keyEquivalent: "")
        menu.addItem(withTitle: "Converti file…", action: #selector(browse), keyEquivalent: "o")
        menu.addItem(withTitle: "Apri la ruota con ↓ mentre trascini…", action: #selector(enableDragKey), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Esci da FLIP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        dragKey.onOpen = { [weak self] urls in self?.showWheel(for: urls, duringDrag: true) }
        dragKey.start()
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
            let target = DropTargetView(frame: window.contentLayoutRect)
            // Appena i file entrano nella finestra, la ruota compare sotto il cursore: si rilascia sul formato.
            target.onDragEntered = { [weak self] urls in self?.showWheel(for: urls, duringDrag: true) }
            target.onDrop = { [weak self] urls in self?.showWheel(for: urls) }
            target.onClick = { [weak self] in self?.browse() }
            window.contentView = target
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

    @objc func enableDragKey() {
        if dragKey.requestPermission() {
            let alert = NSAlert()
            alert.messageText = "Tasto ↓ attivo"
            alert.informativeText = "Trascina uno o più file dal Finder o dalla scrivania, premi ↓ e rilasciali su un formato della ruota."
            alert.runModal()
        }
    }

    /// Apre la ruota centrata sul puntatore. Durante un trascinamento non prende il controllo della tastiera,
    /// così il Finder continua il trascinamento e i file si rilasciano direttamente sul formato.
    func showWheel(for urls: [URL], duringDrag: Bool = false) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if let current = wheelPanel, current.isVisible, let model = current.model,
           Set(model.files) == Set(files), duringDrag {
            return   // già aperta per questi file
        }
        wheelPanel?.close()
        dragWatch?.invalidate()

        let model = WheelModel(files: files)
        let side = WheelGeometry.panelSide
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        var frame = NSRect(x: mouse.x - side / 2, y: mouse.y - side / 2, width: side, height: side)
        if let visible = screen?.frame {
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
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.appearance = NSAppearance(named: .darkAqua)

        let view = WheelView(model: model)
        view.onOtherFiles = { [weak self] urls in self?.showWheel(for: urls) }
        panel.contentView = view
        model.onClose = { [weak self, weak panel] in
            panel?.close()
            self?.dragWatch?.invalidate()
        }
        wheelPanel = panel

        panel.alphaValue = 0
        if duringDrag {
            panel.orderFrontRegardless()
            watchDragEnd(panel)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        // Comparsa in 120 ms, come su Windows.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        Task { await model.load() }
    }

    /// Se il trascinamento finisce senza scegliere un formato, la ruota si chiude da sola.
    private func watchDragEnd(_ panel: WheelPanel) {
        var releasedAt: Date?
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak panel] timer in
            MainActor.assumeIsolated {
                guard let panel, panel.isVisible, let model = panel.model else { timer.invalidate(); return }
                if NSEvent.pressedMouseButtons & 1 != 0 { releasedAt = nil; return }
                if releasedAt == nil { releasedAt = Date() }
                // Il rilascio sulla ruota arriva poco dopo il tasto alzato: si aspetta un attimo.
                guard Date().timeIntervalSince(releasedAt!) > 0.3 else { return }
                timer.invalidate()
                switch model.phase {
                case .choosing, .loading:
                    panel.close()
                    self?.dragWatch = nil
                default:
                    // Conversione partita: la ruota ora si comporta come aperta con un clic.
                    NSApp.activate(ignoringOtherApps: true)
                    panel.makeKey()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatch = timer
    }
}

/// ↓ durante un trascinamento di file, ovunque nel sistema, come il tasto della ruota su Windows.
/// macOS lo permette solo con il consenso in Privacy e sicurezza → Accessibilità.
@MainActor
final class DragKeyMonitor {
    var onOpen: ([URL]) -> Void = { _ in }
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    private var permissionPoll: Timer?

    var isTrusted: Bool { AXIsProcessTrusted() }

    func start() {
        guard keyMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount }
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 125 else { return }
            MainActor.assumeIsolated { self?.keyPressed() }
        }
    }

    private func keyPressed() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
        let pasteboard = NSPasteboard(name: .drag)
        // Solo un trascinamento iniziato dopo l'ultimo clic: non i file di un trascinamento vecchio.
        guard pasteboard.changeCount != changeCountAtMouseDown else { return }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
        if !urls.isEmpty { onOpen(urls) }
    }

    /// Chiede il consenso Accessibilità; restituisce true se c'è già.
    func requestPermission() -> Bool {
        if isTrusted { restart(); return true }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        // Appena concesso, i monitor vanno ricreati perché ricevano i tasti.
        permissionPoll?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isTrusted else { return }
                timer.invalidate()
                self.restart()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPoll = timer
        return false
    }

    private func restart() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        keyMonitor = nil
        mouseMonitor = nil
        start()
    }
}
