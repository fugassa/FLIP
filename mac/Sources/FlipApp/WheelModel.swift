import AppKit
import Foundation

/// Spicchio della ruota: un formato diretto, oppure un gruppo ("+ EXTRA", "+ IMMAGINI"…) con l'anello esterno.
struct WheelSlot: Hashable {
    let label: String
    let format: TargetFormat?
    let children: [TargetFormat]

    var isGroup: Bool { format == nil }

    /// Stessa suddivisione di WheelLayout.Partition su Windows.
    static func partition(_ formats: [TargetFormat]) -> [WheelSlot] {
        let capacity = WheelGeometry.primaryCapacity
        guard formats.count > capacity else {
            return formats.map { WheelSlot(label: $0.shortLabel, format: $0, children: []) }
        }

        let extra = "+ EXTRA"
        if formats.count > 7 + 10 {
            let candidates = Array(formats.dropFirst(6))
            var slots = formats.prefix(6).map { WheelSlot(label: $0.shortLabel, format: $0, children: []) }
            // Gruppi per tipo, il più numeroso per primo ("+ EXTRA" per ultimo).
            var order: [String] = []
            var counts: [String: Int] = [:]
            for format in candidates {
                let label = groupLabel(format)
                if counts[label] == nil { order.append(label) }
                counts[label, default: 0] += 1
            }
            let ranked = order.sorted { (counts[$0]! * ($0 == extra ? -1 : 1)) > (counts[$1]! * ($1 == extra ? -1 : 1)) }
            if ranked.count >= 2, ranked[0] != extra {
                let firstLabel = ranked[0]
                let first = candidates.filter { groupLabel($0) == firstLabel }
                let second = candidates.filter { groupLabel($0) != firstLabel }
                let secondLabels = Set(second.map(groupLabel))
                let secondLabel = secondLabels.count == 1 && secondLabels.first != firstLabel ? secondLabels.first! : extra
                slots.append(WheelSlot(label: firstLabel, format: nil, children: first))
                slots.append(WheelSlot(label: secondLabel, format: nil, children: second))
                return slots
            }
            let half = (candidates.count + 1) / 2
            let part1 = Array(candidates.prefix(half)), part2 = Array(candidates.dropFirst(half))
            let labels1 = Set(part1.map(groupLabel))
            let label1 = labels1.count == 1 ? labels1.first! : extra
            slots.append(WheelSlot(label: label1, format: nil, children: part1))
            slots.append(WheelSlot(label: label1 == extra ? "+ FORMATI" : extra, format: nil, children: part2))
            return slots
        }

        var slots = formats.prefix(capacity - 1).map { WheelSlot(label: $0.shortLabel, format: $0, children: []) }
        let remaining = Array(formats.dropFirst(capacity - 1))
        let labels = Set(remaining.map(groupLabel))
        slots.append(WheelSlot(label: labels.count == 1 ? labels.first! : extra, format: nil, children: remaining))
        return slots
    }

    static func groupLabel(_ format: TargetFormat) -> String {
        switch format.category {
        case "RasterAndRaw", "Vector": return "+ IMMAGINI"
        case "DocumentAndEmail", "Hwp", "TextAndMarkup": return "+ DOC"
        case "Spreadsheet", "Presentation": return "+ OFFICE"
        case "Pdf": return "+ PDF"
        case "EbookAndComic": return "+ EBOOK"
        case "Audio": return "+ AUDIO"
        case "Video": return "+ VIDEO"
        case "DataAndConfig": return "+ DATI"
        case "ArchiveAndDisk": return "+ ARCHIVI"
        case "Cad", "Model3D", "Geospatial": return "+ 3D/CAD"
        case "Subtitle": return "+ SOTTOT."
        default: return "+ EXTRA"
        }
    }
}

/// Stato della ruota: formati, spicchio sotto il cursore, anello esterno aperto, conversione e risultato.
@MainActor
final class WheelModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case choosing
        case converting(progress: Double)
        case done(outputs: [URL], warning: String?)
        case failed(String)
    }

    let files: [URL]
    @Published private(set) var slots: [WheelSlot] = []
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var hovered: Int?
    @Published private(set) var hoveredChild: Int?
    @Published private(set) var expanded: Int?
    /// Spicchi già comparsi nella cascata di apertura (uno ogni 19 ms, come su Windows).
    @Published private(set) var revealed = 0
    /// Formato scelto: resta acceso mentre converte.
    @Published private(set) var chosen: TargetFormat?

    var onClose: () -> Void = {}

    init(files: [URL]) {
        self.files = files
    }

    /// Ruota già pronta, senza motore: per le anteprime.
    init(files: [URL], formats: [TargetFormat]) {
        self.files = files
        self.slots = WheelSlot.partition(formats)
        self.phase = .choosing
        self.revealed = slots.count
    }

    var sourceLabel: String {
        let extensions = Set(files.map { $0.pathExtension.uppercased() })
        return extensions.count == 1 ? extensions.first! : "FILE"
    }

    var title: String {
        files.count == 1 ? files[0].lastPathComponent : "\(files.count) file"
    }

    var fan: Fan? {
        guard let expanded, expanded < slots.count, slots[expanded].isGroup else { return nil }
        return Fan(parentIndex: expanded, primaryCount: slots.count, childCount: slots[expanded].children.count)
    }

    /// Il formato che verrebbe scelto rilasciando o facendo clic adesso.
    var target: TargetFormat? {
        guard let hovered, hovered < slots.count else { return nil }
        if let child = hoveredChild { return slots[hovered].children[safe: child] }
        return slots[hovered].format
    }

    func load() async {
        do {
            let reply = try await Engine.targets(for: files)
            guard !reply.formats.isEmpty else {
                phase = .failed("Nessun formato disponibile per questi file.")
                return
            }
            slots = WheelSlot.partition(reply.formats)
            phase = .choosing
            for index in 0..<slots.count {
                revealed = index + 1
                try? await Task.sleep(nanoseconds: 19_000_000)
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Puntatore e trascinamento

    /// Aggiorna lo spicchio sotto il cursore. `point` è nel quadrato della ruota (WheelGeometry.canvas), nil se fuori.
    func pointer(at point: CGPoint?) {
        guard phase == .choosing else { return }
        guard let point else { setHover(nil, nil, expand: nil); return }
        let (radius, degrees) = WheelGeometry.polar(point)

        // Dentro l'anello aperto: resta aperto e si sceglie un formato del gruppo.
        if let fan, let expanded {
            if let child = fan.hit(radius: radius, degrees: degrees) {
                setHover(expanded, child, expand: expanded)
                return
            }
            let offset = ((degrees - fan.start).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            if radius > WheelGeometry.sectorOuter, radius <= WheelGeometry.fanOuter + 10, offset < fan.sweep {
                setHover(expanded, nil, expand: expanded)   // tra la corona e l'anello, o tra due formati
                return
            }
        }

        if radius < WheelGeometry.sectorInner - 4 {
            setHover(nil, nil, expand: nil)   // nel centro: nessuna scelta
            return
        }
        guard radius <= WheelGeometry.sectorOuter + 22, !slots.isEmpty else {
            setHover(nil, nil, expand: nil)
            return
        }
        let span = WheelGeometry.span(slots.count)
        let index = Int(((degrees + span / 2) / span).rounded(.down)) % slots.count
        setHover(index, nil, expand: slots[index].isGroup ? index : nil)
    }

    private func setHover(_ index: Int?, _ child: Int?, expand: Int?) {
        if hovered != index || hoveredChild != child {
            hovered = index
            hoveredChild = child
            if index != nil { Haptics.tick() }
        }
        if expanded != expand { expanded = expand }
    }

    /// Tastiera: ← → passano da uno spicchio all'altro, ↑ ↓ scorrono i formati di un gruppo aperto.
    func step(_ delta: Int) {
        guard phase == .choosing, !slots.isEmpty else { return }
        let current = hovered ?? (delta > 0 ? -1 : 0)
        let next = ((current + delta) % slots.count + slots.count) % slots.count
        setHover(next, nil, expand: slots[next].isGroup ? next : nil)
    }

    func stepChild(_ delta: Int) {
        guard phase == .choosing, let expanded, let fan else { return }
        let current = hoveredChild ?? (delta > 0 ? -1 : 0)
        let next = ((current + delta) % fan.count + fan.count) % fan.count
        setHover(expanded, next, expand: expanded)
    }

    /// Clic o rilascio: converte nel formato sotto il cursore. Restituisce false se lì non c'è un formato.
    @discardableResult
    func activate() -> Bool {
        guard phase == .choosing, let format = target else { return false }
        start(format)
        return true
    }

    private func start(_ format: TargetFormat, convert: Bool = true) {
        chosen = format
        phase = .converting(progress: 0)
        if convert { Task { await self.convert(to: format.extensionName) } }
    }

    private func convert(to format: String) async {
        do {
            let replies = try await Engine.convert(files, to: format) { [weak self] value in
                Task { @MainActor in
                    guard let self, case .converting = self.phase else { return }
                    self.phase = .converting(progress: value)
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
                try? await Task.sleep(nanoseconds: 1_400_000_000)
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

    // MARK: Anteprime

    func previewHover(_ index: Int, child: Int? = nil) {
        hovered = index
        hoveredChild = child
        expanded = slots[index].isGroup ? index : nil
    }

    func previewProgress(_ index: Int, _ value: Double) {
        if let format = slots[index].format { start(format, convert: false) }
        phase = .converting(progress: value)
    }

    func previewDone(_ index: Int, outputs: [URL]) {
        if let format = slots[index].format { start(format, convert: false) }
        phase = .done(outputs: outputs, warning: nil)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Lo scatto leggero del trackpad al passaggio su un formato, al posto del "tick" sonoro di Windows.
enum Haptics {
    @MainActor static func tick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
