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

// --self-test <formato> <file>: chiede i formati e converte passando dallo stesso codice della ruota,
// per verificare che il motore incluso nell'app risponda.
if let index = arguments.firstIndex(of: "--self-test"), index + 2 < arguments.count {
    let format = arguments[index + 1]
    let files = arguments[(index + 2)...].map { URL(fileURLWithPath: $0) }
    let done = DispatchSemaphore(value: 0)
    var status: Int32 = 1
    Task.detached {
        do {
            let targets = try await Engine.targets(for: files)
            print("Formati:", targets.formats.map(\.shortLabel).joined(separator: " "))
            let replies = try await Engine.convert(files, to: format) { _ in }
            for reply in replies {
                print(reply.success ? "OK" : "ERRORE", reply.outputs.joined(separator: ", "), reply.error ?? "")
            }
            status = replies.allSatisfy(\.success) ? 0 : 1
        } catch {
            print("ERRORE", error.localizedDescription)
        }
        done.signal()
    }
    done.wait()
    exit(status)
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
