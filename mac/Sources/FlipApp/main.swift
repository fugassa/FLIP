import AppKit
import SwiftUI

// --render-preview <cartella>: salva immagini della ruota e della finestra senza aprire l'interfaccia,
// per controllarle e per la documentazione.
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--render-preview"), index + 1 < arguments.count {
    MainActor.assumeIsolated {
        Preview.render(into: URL(fileURLWithPath: arguments[index + 1]))
    }
    exit(0)
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
