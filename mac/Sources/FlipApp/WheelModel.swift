import AppKit
import Foundation

/// Stato della ruota: formati disponibili, pagina, conversione in corso e risultato.
@MainActor
final class WheelModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case choosing
        case converting(format: String, progress: Double)
        case done(outputs: [URL], warning: String?)
        case failed(String)
    }

    enum Slot: Hashable {
        case format(TargetFormat)
        case more(remaining: Int)

        var label: String {
            switch self {
            case .format(let format): return format.shortLabel
            case .more: return "ALTRI"
            }
        }
    }

    /// Settori visibili insieme: come la ruota di Windows, il resto va in pagine successive (Tab o rotella).
    static let capacity = 12

    let files: [URL]
    @Published private(set) var formats: [TargetFormat] = []
    @Published private(set) var page = 0
    @Published private(set) var phase: Phase = .loading
    @Published var hovered: Int?
    /// Formato scelto: resta evidenziato mentre converte e alla fine.
    @Published private(set) var chosen: String?
    /// La ruota si apre con un'animazione; le anteprime la mostrano già aperta.
    @Published var opened = false

    var onClose: () -> Void = {}

    init(files: [URL]) {
        self.files = files
    }

    /// Ruota già pronta, senza motore: per le anteprime.
    init(files: [URL], formats: [TargetFormat], phase: Phase = .choosing) {
        self.files = files
        self.formats = formats
        self.phase = phase
        self.opened = true
    }

    var title: String {
        files.count == 1 ? files[0].lastPathComponent : "\(files.count) file"
    }

    var pageCount: Int {
        formats.count <= Self.capacity ? 1 : Int((Double(formats.count) / Double(Self.capacity - 1)).rounded(.up))
    }

    var slots: [Slot] {
        guard formats.count > Self.capacity else { return formats.map(Slot.format) }
        let perPage = Self.capacity - 1
        let start = page * perPage
        let visible = formats[start..<min(start + perPage, formats.count)].map(Slot.format)
        return visible + [.more(remaining: formats.count - visible.count)]
    }

    func load() async {
        do {
            let reply = try await Engine.targets(for: files)
            formats = reply.formats
            phase = formats.isEmpty ? .failed("Nessun formato disponibile per questi file.") : .choosing
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func nextPage() {
        guard pageCount > 1, phase == .choosing else { return }
        page = (page + 1) % pageCount
        hovered = nil
    }

    func previousPage() {
        guard pageCount > 1, phase == .choosing else { return }
        page = (page + pageCount - 1) % pageCount
        hovered = nil
    }

    func choose(_ slot: Slot, startConversion: Bool = true) {
        switch slot {
        case .more:
            nextPage()
        case .format(let format):
            guard phase == .choosing else { return }
            chosen = format.extensionName
            phase = .converting(format: format.shortLabel, progress: 0)
            if startConversion { Task { await convert(to: format.extensionName) } }
        }
    }

    func showProgressForPreview(_ value: Double) {
        if case .converting(let format, _) = phase { phase = .converting(format: format, progress: value) }
    }

    func showResultForPreview(_ outputs: [URL]) { phase = .done(outputs: outputs, warning: nil) }

    private func convert(to format: String) async {
        do {
            let replies = try await Engine.convert(files, to: format) { [weak self] value in
                Task { @MainActor in
                    guard let self, case .converting(let current, _) = self.phase else { return }
                    self.phase = .converting(format: current, progress: value)
                }
            }
            let failures = replies.filter { !$0.success }
            if let failure = failures.first, failures.count == replies.count {
                phase = .failed(failure.error ?? "Conversione non riuscita.")
                return
            }
            let outputs = replies.flatMap(\.outputs).map { URL(fileURLWithPath: $0) }
            let warning = failures.first.map { "\(failures.count) file non convertiti: \($0.error ?? "")" }
                ?? replies.compactMap(\.warning).first
            phase = .done(outputs: outputs, warning: warning)
            if warning == nil {
                // Come su Windows: il risultato si vede un attimo, poi la ruota si chiude da sola.
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                if case .done = phase { onClose() }
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func revealOutputs() {
        guard case .done(let outputs, _) = phase, !outputs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
        onClose()
    }
}
