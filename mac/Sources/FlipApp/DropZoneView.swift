import SwiftUI
import UniformTypeIdentifiers

/// Evidenziazione mentre si trascina sopra la finestra (al posto di @State, che senza Xcode non è disponibile).
final class DropState: ObservableObject {
    @Published var targeted = false
}

/// Finestra piccola su cui trascinare i file: il primo modo di usare FLIP su Mac, senza permessi speciali.
struct DropZoneView: View {
    let onFiles: ([URL]) -> Void
    let onBrowse: () -> Void
    @ObservedObject var state = DropState()
    private var targeted: Bool { state.targeted }

    var body: some View {
        DropZoneContent(targeted: targeted)
            .onTapGesture(perform: onBrowse)
            .onDrop(of: [.fileURL], isTargeted: $state.targeted) { providers in
                Task { onFiles(await Self.urls(from: providers)) }
                return true
            }
    }

    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let url = await withCheckedContinuation({ (continuation: CheckedContinuation<URL?, Never>) in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }) {
                urls.append(url)
            }
        }
        return urls
    }
}

/// La grafica della finestra di rilascio, separata per poterla disegnare nelle anteprime.
struct DropZoneContent: View {
    let targeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(targeted ? Palette.accent : .white.opacity(0.85))
            Text("Trascina qui i file")
                .font(.system(size: 15, weight: .semibold))
            Text("oppure fai clic per sceglierli")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(targeted ? Palette.accent : Color.white.opacity(0.22),
                              style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .background(RoundedRectangle(cornerRadius: 16).fill(targeted ? Palette.accent.opacity(0.10) : .clear))
        )
        .padding(14)
        .background(Palette.ring)
        .contentShape(Rectangle())
    }
}
