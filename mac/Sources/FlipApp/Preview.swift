import AppKit
import SwiftUI

/// Immagini della ruota negli stati principali, con dati d'esempio.
@MainActor
enum Preview {
    static func render(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = [URL(fileURLWithPath: "/tmp/IMG_0042.heic")]
        let formats = ["jpg", "png", "webp", "pdf", "tiff", "gif", "bmp", "ico", "pdfa", "avif"].map {
            TargetFormat(extensionName: $0, name: $0.uppercased(), category: "RasterAndRaw")
        }
        let many = ["pdf", "docx", "md", "html", "txt", "odt", "rtf", "epub", "png", "jpg", "webp", "fb2", "rst", "pdfa", "json", "csv"].map {
            TargetFormat(extensionName: $0, name: $0.uppercased(), category: "TextAndMarkup")
        }

        let hovered = WheelModel(files: photo, formats: formats)
        hovered.hovered = 3
        save(WheelView(model: hovered), "wheel.png", folder)

        save(WheelView(model: WheelModel(files: [URL(fileURLWithPath: "/tmp/relazione.docx")], formats: many)), "wheel-pages.png", folder)
        save(WheelView(model: WheelModel(files: photo, formats: formats, phase: .converting(format: "pdf", progress: 0.62))), "wheel-converting.png", folder)
        save(WheelView(model: WheelModel(files: photo, formats: formats,
                                          phase: .done(outputs: [URL(fileURLWithPath: "/tmp/IMG_0042.jpg")], warning: nil))), "wheel-done.png", folder)
        save(DropZoneView(onFiles: { _ in }, onBrowse: {}).frame(width: 300, height: 200), "drop.png", folder)
    }

    private static func save<V: View>(_ view: V, _ name: String, _ folder: URL) {
        // La ruota appare con un'animazione: nell'anteprima va mostrata già aperta.
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).transaction { $0.disablesAnimations = true })
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: folder.appendingPathComponent(name))
    }
}
