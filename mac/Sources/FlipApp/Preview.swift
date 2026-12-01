import AppKit
import SwiftUI

/// Immagini della ruota negli stati principali, con dati d'esempio, su fondo trasparente.
@MainActor
enum Preview {
    static func render(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = [URL(fileURLWithPath: "/tmp/IMG_0042.heic")]
        let images = [("jpg", "JPEG"), ("png", "PNG"), ("webp", "WebP Image"), ("pdf", "PDF Document"),
                      ("tiff", "TIFF"), ("gif", "GIF"), ("bmp", "Bitmap"), ("avif", "AVIF")].map {
            TargetFormat(extensionName: $0.0, label: nil, name: $0.1, category: "RasterAndRaw")
        }
        let document = [URL(fileURLWithPath: "/tmp/Relazione.docx")]
        let many = ["pdf", "docx", "md", "html", "txt", "odt", "rtf", "epub", "png", "jpg", "webp", "fb2", "rst", "pdfa", "json", "csv"].map {
            TargetFormat(extensionName: $0, label: $0 == "pdfa" ? "PDF/A" : nil, name: $0.uppercased(),
                         category: ["png", "jpg", "webp"].contains($0) ? "RasterAndRaw" : $0 == "pdfa" ? "Pdf" : "DocumentAndEmail")
        }

        save(WheelModel(files: photo, formats: images), "wheel.png", folder)

        let hovered = WheelModel(files: photo, formats: images)
        hovered.previewHover(3)
        save(hovered, "wheel-hover.png", folder)

        let grouped = WheelModel(files: document, formats: many)
        if let group = grouped.slots.firstIndex(where: \.isGroup) { grouped.previewHover(group, child: 1) }
        save(grouped, "wheel-group.png", folder)

        let converting = WheelModel(files: photo, formats: images)
        converting.previewProgress(0, 0.62)
        save(converting, "wheel-converting.png", folder)

        let done = WheelModel(files: photo, formats: images)
        done.previewDone(0, outputs: [URL(fileURLWithPath: "/tmp/IMG_0042.jpg")])
        save(done, "wheel-done.png", folder)

        // Solo la grafica: il generatore di immagini non disegna l'area che riceve i file.
        saveSwiftUI(DropZoneContent(targeted: false).frame(width: 300, height: 200), "drop.png", folder)
        saveSwiftUI(DropZoneContent(targeted: true).frame(width: 300, height: 200), "drop-targeted.png", folder)
    }

    private static func save(_ model: WheelModel, _ name: String, _ folder: URL) {
        let view = WheelView(model: model)
        view.appearance = NSAppearance(named: .darkAqua)
        guard let rep = view.snapshot(), let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: folder.appendingPathComponent(name))
    }

    private static func saveSwiftUI<V: View>(_ view: V, _ name: String, _ folder: URL) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: folder.appendingPathComponent(name))
    }
}
