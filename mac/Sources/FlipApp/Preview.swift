import AppKit
import SwiftUI

/// Immagini della ruota negli stati principali, con dati d'esempio.
@MainActor
enum Preview {
    static func render(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = [URL(fileURLWithPath: "/tmp/IMG_0042.heic")]
        let formats = ["jpg", "png", "webp", "pdf", "tiff", "gif", "bmp", "ico", "pdfa", "avif"].map {
            TargetFormat(extensionName: $0, label: $0 == "pdfa" ? "PDF/A" : nil, name: $0 == "pdfa" ? "PDF/A-2b" : $0.uppercased(), category: "RasterAndRaw")
        }
        let many = ["pdf", "docx", "md", "html", "txt", "odt", "rtf", "epub", "png", "jpg", "webp", "fb2", "rst", "pdfa", "json", "csv"].map {
            TargetFormat(extensionName: $0, label: $0 == "pdfa" ? "PDF/A" : nil, name: $0.uppercased(), category: "TextAndMarkup")
        }

        let hovered = WheelModel(files: photo, formats: formats)
        hovered.hovered = 3
        save(WheelView(model: hovered), "wheel.png", folder)

        save(WheelView(model: WheelModel(files: [URL(fileURLWithPath: "/tmp/relazione.docx")], formats: many)), "wheel-pages.png", folder)
        let converting = WheelModel(files: photo, formats: formats)
        converting.choose(.format(formats[3]), startConversion: false)
        converting.showProgressForPreview(0.62)
        save(WheelView(model: converting), "wheel-converting.png", folder)
        let done = WheelModel(files: photo, formats: formats)
        done.choose(.format(formats[0]), startConversion: false)
        done.showResultForPreview([URL(fileURLWithPath: "/tmp/IMG_0042.jpg")])
        save(WheelView(model: done), "wheel-done.png", folder)
        // Solo la grafica: il generatore di immagini non disegna l'area che riceve i file.
        save(DropZoneContent(targeted: false).frame(width: 300, height: 200), "drop.png", folder)
        save(DropZoneContent(targeted: true).frame(width: 300, height: 200), "drop-targeted.png", folder)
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
