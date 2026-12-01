import AppKit
import SwiftUI

/// Evidenziazione mentre si trascina sopra la finestra (al posto di @State, che senza Xcode non è disponibile).
final class DropState: ObservableObject {
    @Published var targeted = false
}

/// Finestra piccola su cui trascinare i file: appena entrano, la ruota compare sotto il cursore.
/// È AppKit e non SwiftUI perché deve accorgersi del trascinamento prima del rilascio.
@MainActor
final class DropTargetView: NSView {
    var onDragEntered: ([URL]) -> Void = { _ in }
    var onDrop: ([URL]) -> Void = { _ in }
    var onClick: () -> Void = {}
    private let state = DropState()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let content = NSHostingView(rootView: DropZoneBinding(state: state))
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    // Il clic arriva a questa vista e non a quella SwiftUI.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseUp(with event: NSEvent) { onClick() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let files = urls(sender)
        guard !files.isEmpty else { return [] }
        state.targeted = true
        onDragEntered(files)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { state.targeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        state.targeted = false
        let files = urls(sender)
        guard !files.isEmpty else { return false }
        onDrop(files)
        return true
    }
}

private struct DropZoneBinding: View {
    @ObservedObject var state: DropState
    var body: some View { DropZoneContent(targeted: state.targeted) }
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
