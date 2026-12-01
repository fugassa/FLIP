import AppKit
import PDFKit
import Vision

// flip-pdf <input.pdf> <output> <md|txt|html>
//
// Legge le pagine come le vede una persona (riconoscimento documenti di macOS 26: titoli, paragrafi, elenchi,
// tabelle) e ne ricava Markdown, testo o HTML. Dove il PDF ha un livello di testo vero usa quel testo, esatto;
// dove il testo è disegnato come forme o è una scansione usa quello riconosciuto.
// Avanzamento su stderr ("NN%"), errori su stderr con uscita diversa da 0.

// MARK: Geometria

/// Rettangolo normalizzato 0…1 con l'origine in alto a sinistra.
struct Box {
    var minX: CGFloat, maxX: CGFloat, top: CGFloat, bottom: CGFloat

    init(minX: CGFloat, maxX: CGFloat, top: CGFloat, bottom: CGFloat) {
        self.minX = minX; self.maxX = maxX; self.top = top; self.bottom = bottom
    }

    /// Da Vision (origine in basso a sinistra).
    init(_ rect: NormalizedRect) {
        self.init(minX: rect.origin.x, maxX: rect.origin.x + rect.width,
                  top: 1 - (rect.origin.y + rect.height), bottom: 1 - rect.origin.y)
    }

    var width: CGFloat { maxX - minX }
    var height: CGFloat { bottom - top }
    var midX: CGFloat { (minX + maxX) / 2 }
    var midY: CGFloat { (top + bottom) / 2 }

    func union(_ other: Box) -> Box {
        Box(minX: min(minX, other.minX), maxX: max(maxX, other.maxX), top: min(top, other.top), bottom: max(bottom, other.bottom))
    }

    func contains(x: CGFloat, y: CGFloat) -> Bool {
        x >= minX - 0.004 && x <= maxX + 0.004 && y >= top - 0.004 && y <= bottom + 0.004
    }

    func horizontalOverlap(_ other: Box) -> CGFloat { max(0, min(maxX, other.maxX) - max(minX, other.minX)) }
    func verticalOverlap(_ other: Box) -> CGFloat { max(0, min(bottom, other.bottom) - max(top, other.top)) }
}

// MARK: Testo

/// Una riga letta, con le misure per riconoscere titoli e grassetto.
struct Line {
    var text: String
    var box: Box
    var height: CGFloat
    var charWidth: CGFloat
    /// Spessore medio dei tratti in pixel: il grassetto è più spesso. 0 se non misurato.
    var stroke: CGFloat
    /// Dimensione del carattere nel testo vero del file, se c'è.
    var points: CGFloat?
    var isTitle: Bool
}

/// Paragrafo libero (fuori da tabelle ed elenchi), con le misure per riconoscere i titoli.
struct Paragraph {
    var text: String
    var box: Box
    var lineCount: Int
    var lineHeight: CGFloat
    var charWidth: CGFloat
    var isTitle: Bool
    var lines: [Line] = []
    var bold = false

    init(text: String, box: Box, lineCount: Int, lineHeight: CGFloat, charWidth: CGFloat, isTitle: Bool) {
        self.text = text; self.box = box; self.lineCount = lineCount
        self.lineHeight = lineHeight; self.charWidth = charWidth; self.isTitle = isTitle
    }

    init?(lines: [Line]) {
        guard let box = unionAll(lines.map(\.box)) else { return nil }
        let widths = lines.filter { $0.text.count >= 3 }.map(\.charWidth)
        self.init(text: joinLines(lines.map(\.text)), box: box, lineCount: lines.count,
                  lineHeight: lines.map(\.height).reduce(0, +) / CGFloat(lines.count),
                  charWidth: widths.isEmpty ? 0 : widths.reduce(0, +) / CGFloat(widths.count),
                  isTitle: lines.contains { $0.isTitle })
        self.lines = lines
    }
}

enum Block {
    case paragraph(Paragraph)
    case heading(String, level: Int)
    case list([String], ordered: Bool)
    case table([[String]])
}

struct Placed {
    var top: CGFloat
    var block: Block
}

extension String {
    /// Caratteri a larghezza piena (（+9%）) in quelli normali; spazi ripetuti in uno.
    var cleaned: String {
        var scalars = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            if (0xFF01...0xFF5E).contains(scalar.value), let normal = Unicode.Scalar(scalar.value - 0xFEE0) {
                scalars.append(normal)
            } else if scalar.value == 0x3000 || scalar == "\u{00A0}" {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        var text = String(scalars).split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Spazi che il riconoscimento aggiunge attorno ai riquadri del codice: "( build_*.m )", "run_23x\" .", "log_*. txt".
        text = text.replacingOccurrences(of: "([(\\[]) ", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: " ([)\\]])", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: " ([,;:.])(?=\\s|$)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "(\\w)\\. (png|jpe?g|gif|txt|mat|pdf|md|csv|json|xlsx?|docx?|pptx?|html?|py|js|zip)\\b",
                                         with: "$1.$2", options: .regularExpression)
        return text
    }
}

/// Righe unite in un paragrafo; "parola-" a fine riga seguita da minuscola si ricompone.
func joinLines(_ lines: [String]) -> String {
    var result = ""
    for line in lines.map(\.cleaned) where !line.isEmpty {
        if result.isEmpty { result = line; continue }
        if result.hasSuffix("-"), let previous = result.dropLast().last, previous.isLetter,
           let next = line.first, next.isLowercase {
            result.removeLast()
            result += line
        } else if result.hasSuffix("–"), let previous = result.dropLast().last, previous.isLetter || previous.isNumber,
                  let next = line.first, next.isLetter || next.isNumber {
            result += line   // "macchina–" / "prodotto", "40–" / "160 h"
        } else {
            result += " " + line
        }
    }
    return result
}

/// Somiglianza 0…1 tra due testi (già puliti), ignorando le maiuscole e il tipo di trattino.
func similarity(_ a: String, _ b: String) -> Double {
    similarity(Array(dashless(a)), Array(dashless(b)))
}

/// Distanza di modifica su testi già confrontabili (dashless): si usa nei cicli, senza rifare la conversione.
func similarity(_ x: [Character], _ y: [Character]) -> Double {
    if x == y { return 1 }
    if x.isEmpty || y.isEmpty { return 0 }
    var previous = Array(0...y.count)
    var current = [Int](repeating: 0, count: y.count + 1)
    for i in 1...x.count {
        current[0] = i
        for j in 1...y.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
        }
        swap(&previous, &current)
    }
    return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
}

// MARK: Pagina

/// PDFKit non regge chiamate da più thread insieme: le pagine si leggono in parallelo, ma disegno e testo del
/// file passano uno alla volta.
let pdfKit = NSLock()
func withPDFKit<T>(_ body: () -> T) -> T { pdfKit.lock(); defer { pdfKit.unlock() }; return body() }

/// La pagina disegnata in bianco, più l'accesso ai pixel per cercare i trattini che il riconoscimento salta.
struct PageImage {
    let image: CGImage
    private let pixels: [UInt8]
    let width: Int, height: Int

    init(page: PDFPage) {
        let (bounds, rotation) = withPDFKit { (page.bounds(for: .mediaBox), page.rotation) }
        let rotated = rotation % 180 != 0
        let points = rotated ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
        // Circa 216 dpi, senza superare i 3600 pixel per lato.
        let scale = min(3, 3600 / max(points.width, points.height))
        let w = Int(points.width * scale), h = Int(points.height * scale)
        width = w
        height = h
        var buffer = [UInt8](repeating: 255, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let made: CGImage? = withPDFKit { buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            page.draw(with: .mediaBox, to: context)
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()
        } }
        image = made!
        pixels = buffer
    }

    /// Il riquadro dei pixel scuri nel rettangolo, in pixel; nil se è vuoto.
    func ink(in box: Box) -> CGRect? {
        let x0 = max(0, Int(box.minX * CGFloat(width))), x1 = min(width - 1, Int(box.maxX * CGFloat(width)))
        let y0 = max(0, Int(box.top * CGFloat(height))), y1 = min(height - 1, Int(box.bottom * CGFloat(height)))
        guard x1 > x0, y1 > y0 else { return nil }
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        for y in y0...y1 {
            let row = y * width * 4
            for x in x0...x1 {
                let i = row + x * 4
                let luminance = (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10
                if luminance < 150 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Spessore medio dei tratti nel rettangolo (lunghezza media dei tratti scuri orizzontali), in pixel.
    /// Le linee lunghe (sottolineature, bordi) non contano.
    func stroke(in box: Box) -> CGFloat {
        let x0 = max(0, Int(box.minX * CGFloat(width))), x1 = min(width - 1, Int(box.maxX * CGFloat(width)))
        let y0 = max(0, Int(box.top * CGFloat(height))), y1 = min(height - 1, Int(box.bottom * CGFloat(height)))
        guard x1 > x0, y1 > y0 else { return 0 }
        let longest = max(2, (y1 - y0) / 2)
        var runs = 0, total = 0
        for y in y0...y1 {
            let row = y * width * 4
            var run = 0
            for x in x0...x1 {
                let i = row + x * 4
                if (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10 < 150 {
                    run += 1
                } else if run > 0 {
                    if run < longest { runs += 1; total += run }
                    run = 0
                }
            }
        }
        return runs > 0 ? CGFloat(total) / CGFloat(runs) : 0
    }

    /// Un segno corto e orizzontale (un "–" o "-"): il riconoscimento ignora i segni isolati.
    func isDash(_ ink: CGRect, textHeight: CGFloat) -> Bool {
        let text = textHeight * CGFloat(height)
        return ink.height <= max(2, text * 0.3) && ink.width >= ink.height * 2 && ink.width <= text * 1.6
    }

    /// Rilegge da solo un pezzetto di pagina, con margine bianco: i caratteri isolati ("0", "A") sfuggono alla
    /// lettura della pagina intera. Un segno stretto non viene letto nemmeno da solo, quindi si ripete tre volte
    /// ("000") e si tiene il risultato solo se è davvero una ripetizione.
    func read(_ ink: CGRect, textHeight: CGFloat) async -> String {
        let crop = ink.insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard let piece = image.cropping(to: crop) else { return "" }
        let single = crop.width < textHeight * CGFloat(height) * 1.5
        // La pagina è già a ~216 dpi: ingrandire ancora peggiora la lettura.
        for spacing in single ? [0.3, 0.1] : [0.0] {
            let text = await recognize(piece, size: crop.size, copies: single ? 3 : 1, spacing: crop.width * spacing)
            guard single else { return text }
            let compact = Array(text.filter { !$0.isWhitespace })
            if compact.count == 3, Set(compact).count == 1 { return String(compact[0]) }
        }
        return ""
    }

    private func recognize(_ piece: CGImage, size: CGSize, copies: Int, spacing: CGFloat) async -> String {
        let pad: CGFloat = 40
        let w = Int(size.width * CGFloat(copies) + spacing * CGFloat(copies - 1) + pad * 2)
        let h = Int(size.height + pad * 2)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "" }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for copy in 0..<copies {
            context.draw(piece, in: CGRect(x: pad + CGFloat(copy) * (size.width + spacing), y: pad, width: size.width, height: size.height))
        }
        guard let composed = context.makeImage() else { return "" }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard let lines = try? await request.perform(on: composed) else { return "" }
        return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").cleaned
    }
}

/// Il livello di testo del PDF, se c'è: le righe riconosciute che combaciano prendono il testo esatto.
struct TextLayer {
    let page: PDFPage
    let bounds: CGRect
    let usable: Bool
    /// Il testo della pagina è soprattutto testo vero: allora quello che si legge solo sull'immagine (schemi,
    /// loghi, formule disegnate, foto) non è testo del documento e si scarta. Se invece il testo è disegnato come
    /// forme o scansionato, e il file ha solo qualche frammento (il codice, il numero di pagina), si tiene tutto.
    let separatesPictures: Bool

    /// `recognized`: quante lettere si leggono sull'immagine della pagina.
    init(page: PDFPage, recognized: Int) {
        self.page = page
        let (bounds, string, rotation) = withPDFKit { (page.bounds(for: .mediaBox), page.string ?? "", page.rotation) }
        self.bounds = bounds
        usable = rotation == 0 && !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let letters = string.filter(\.isLetter).count
        separatesPictures = usable && letters >= 20 && Double(letters) >= 0.4 * Double(recognized)
    }

    func text(of line: RecognizedTextObservation) -> String { read(line).text }

    /// Il testo del file nel rettangolo (in punti PDF), con i simboli di Word tradotti, e la dimensione del carattere.
    private func selection(in rect: CGRect) -> (text: String, points: CGFloat?) {
        guard let attributed = withPDFKit({ page.selection(for: rect)?.attributedString }) else { return ("", nil) }
        var text = "", weighted: CGFloat = 0, counted = 0
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            let font = value as? NSFont
            let piece = (attributed.string as NSString).substring(with: range)
            text += symbols(piece, font: font?.fontName ?? "")
            let visible = piece.filter { !$0.isWhitespace }.count
            if let font, visible > 0 { weighted += font.pointSize * CGFloat(visible); counted += visible }
        }
        return (text.replacingOccurrences(of: "\n", with: " ").cleaned, counted > 0 ? weighted / CGFloat(counted) : nil)
    }

    /// Il testo della riga, se sta nel testo vero della pagina (sempre sì dove la pagina non ne ha) e la
    /// dimensione del carattere nel file.
    func read(_ line: RecognizedTextObservation) -> (text: String, inText: Bool, points: CGFloat?) {
        let recognized = line.transcript.cleaned
        guard usable else { return (recognized, true, nil) }
        let b = line.boundingBox
        let rect = CGRect(x: bounds.minX + b.origin.x * bounds.width, y: bounds.minY + b.origin.y * bounds.height,
                          width: b.width * bounds.width, height: b.height * bounds.height).insetBy(dx: -1, dy: -1)
        let (selected, points) = selection(in: rect)
        guard !selected.isEmpty else {
            // Il riquadro letto a volte è un po' spostato rispetto al testo del file: si cerca la riga lì attorno.
            let nearby = selection(in: rect.insetBy(dx: -rect.height, dy: -rect.height)).text
            let found = !separatesPictures || (!nearby.isEmpty && similarity(trimmed(nearby, toMatch: recognized), recognized) >= 0.5)
            if !found, ProcessInfo.processInfo.environment["FLIP_PDF_DEBUG"] != nil {
                FileHandle.standardError.write(Data("fuori dal testo: '\(recognized)' (vuoto)\n".utf8))
            }
            return (recognized, found, nil)
        }
        let exact = trimmed(selected, toMatch: recognized)
        let likeness = similarity(exact, recognized)
        let inText = !separatesPictures || likeness >= 0.5
        if !inText, ProcessInfo.processInfo.environment["FLIP_PDF_DEBUG"] != nil {
            FileHandle.standardError.write(Data("fuori dal testo: '\(recognized)' ≠ '\(exact)'\n".utf8))
        }
        // Al massimo un carattere diverso ogni dieci (almeno uno: "≈ uguale" letto "= uguale").
        let allowed = max(1, Double(max(exact.count, recognized.count)) * 0.1)
        guard Double(max(exact.count, recognized.count)) * (1 - likeness) <= allowed + 0.001 else {
            return (recognized, inText, inText ? points : nil)
        }
        return (dropSpuriousSpaces(exact, comparedWith: recognized), true, points)
    }

    /// Solo le righe che stanno nel testo vero della pagina.
    /// (Le righe dei paragrafi usano read, che porta anche la dimensione del carattere.)
    func texts(of lines: [RecognizedTextObservation]) -> [String] {
        lines.map(read).filter(\.inText).map(\.text)
    }

    /// La selezione segue l'ordine del file e a volte prende anche il testo della cella accanto ("… var.m) –"):
    /// si tolgono parole all'inizio o alla fine finché il testo combacia meglio con la riga letta.
    private func trimmed(_ selected: String, toMatch recognized: String) -> String {
        let words = selected.split(separator: " ").map(String.init)
        guard words.count > 1 else { return selected }
        let target = Array(dashless(recognized))
        let comparable = words.map { Array(dashless($0)) }
        func joined(_ range: Range<Int>) -> [Character] {
            Array(comparable[range].joined(separator: [" "]))
        }
        var best = 0..<words.count, bestScore = similarity(joined(best), target)
        guard bestScore < 1 else { return selected }
        let limit = min(6, words.count - 1)
        for front in 0...limit {
            for back in 0...(limit - front) where front + back > 0 && front + back < words.count {
                let range = front..<(words.count - back)
                // Troppo più corto o più lungo della riga letta: non può combaciare meglio.
                let length = comparable[range].reduce(range.count - 1) { $0 + $1.count }
                guard abs(length - target.count) < max(target.count, length) / 2 + 2 else { continue }
                let score = similarity(joined(range), target)
                if score > bestScore + 0.001 { best = range; bestScore = score }
            }
        }
        return words[best].joined(separator: " ")
    }

    func text(of container: DocumentObservation.Container.Text) -> String {
        joinLines(texts(of: container.lines))
    }
}

/// Word scrive frecce e pallini con i font simbolo: nel file restano lettere ("à" è →, "§" è ▪).
func symbols(_ text: String, font: String) -> String {
    if font.hasPrefix("Wingdings") {
        let map: [Character: String] = ["à": "→", "ß": "←", "á": "↑", "â": "↓", "è": "➔", "§": "▪", "Ø": "➢", "ü": "✓",
                                        "û": "✗", "l": "●", "n": "■", "q": "❑", "v": "❖", "w": "◆", "Ÿ": "•"]
        return String(text.flatMap { map[$0] ?? String($0) })
    }
    if font.hasPrefix("Symbol") {
        return text.replacingOccurrences(of: "·", with: "•")
    }
    return text
}

/// Il file a volte ha uno spazio dove cambia carattere ("analisi _231"): se la lettura non lo vede, si toglie.
/// Gli altri spazi del file ("116 h", "2.00 / 4.00") restano.
func dropSpuriousSpaces(_ exact: String, comparedWith recognized: String) -> String {
    let characters = Array(exact)
    var result = ""
    for (index, character) in characters.enumerated() {
        if character == " ", index > 0, index + 1 < characters.count {
            let before = characters[index - 1], after = characters[index + 1]
            // Solo attorno a "_" e al punto di un nome di file: lì il file cambia carattere (codice).
            let symbol = before == "_" || after == "_" || (before == "." && after.isLetter)
            if symbol, recognized.contains(String([before, after])), !recognized.contains(String([before, " ", after])) {
                continue
            }
        }
        result.append(character)
    }
    return result
}

// MARK: Lettura

func readPage(_ page: PDFPage) async throws -> [Placed] {
    let picture = PageImage(page: page)
    var request = RecognizeDocumentsRequest()
    request.textRecognitionOptions.automaticallyDetectLanguage = true
    request.textRecognitionOptions.useLanguageCorrection = true
    request.barcodeDetectionOptions.enabled = false
    let observations = try await request.perform(on: picture.image)
    let layer = TextLayer(page: page, recognized: observations.map { $0.document.text.transcript.filter(\.isLetter).count }.reduce(0, +))

    var placed: [Placed] = []
    for observation in observations {
        let document = observation.document
        var claimed: [Box] = []

        for table in document.tables {
            let box = Box(table.boundingRegion.boundingBox)
            // Una tabella che non sta nel testo vero è uno schema disegnato: si salta tutta. Non copre i paragrafi
            // sotto: a volte il riconoscimento la allarga su testo vero, che così resta.
            let tableLines = table.rows.flatMap { $0 }.flatMap { $0.content.text.lines }.map(layer.read)
            if !tableLines.isEmpty, tableLines.filter(\.inText).count * 2 < tableLines.count { continue }
            claimed.append(box)
            var cells: [(row: Int, column: Int, text: String, box: Box?, lines: [String])] = []
            for row in table.rows {
                let lines = row.map { cell in cell.content.text.lines.map { layer.text(of: $0) } }
                for (position, cell) in row.enumerated() {
                    // A volte una riga della cella accanto finisce anche in questa ("–", "A", "98 / 103 h"): se è
                    // uguale a una riga di un'altra cella della stessa riga di tabella, qui si toglie.
                    let others = Set(lines.enumerated().filter { $0.offset != position && !$0.element.isEmpty }
                        .map { dashless(joinLines($0.element)) })
                    let own = lines[position]
                    var kept = own.count > 1 ? own.filter { !others.contains(dashless($0)) } : own
                    // …o in coda a una riga: "analisi_234/Cutlit_fail, A" con "A" nella colonna dopo.
                    kept = kept.map { line in
                        for other in others where other.count <= 12 && dashless(line).hasSuffix(" " + other) && line.count > other.count + 1 {
                            return String(line.dropLast(other.count + 1))
                        }
                        return line
                    }
                    let text = joinLines(kept.isEmpty ? own : kept)
                    let cellBox = text.isEmpty ? nil : Box(cell.content.text.boundingRegion.boundingBox)
                    cells.append((cell.rowRange.lowerBound, cell.columnRange.lowerBound, text, cellBox, kept.isEmpty ? own : kept))
                }
            }
            let rowCount = (cells.map(\.row).max() ?? -1) + 1
            let columnCount = (cells.map(\.column).max() ?? -1) + 1
            var grid = [[String]](repeating: [String](repeating: "", count: columnCount), count: rowCount)
            var boxes = [[Box?]](repeating: [Box?](repeating: nil, count: columnCount), count: rowCount)
            var cellLines = [[[String]]](repeating: [[String]](repeating: [], count: columnCount), count: rowCount)
            for cell in cells where grid[cell.row][cell.column].isEmpty {
                grid[cell.row][cell.column] = cell.text
                boxes[cell.row][cell.column] = cell.box
                cellLines[cell.row][cell.column] = cell.lines
            }
            let read = grid
            await fillEmptyCells(&grid, boxes: boxes, picture: picture)
            // Il segno trovato nella cella vuota a volte Vision l'aveva già attaccato alla cella a sinistra
            // ("… var.m) –" | ""): resta solo nella sua colonna.
            for row in grid.indices {
                for column in 1..<max(1, grid[row].count) where read[row][column].isEmpty && !grid[row][column].isEmpty {
                    let mark = " " + dashless(grid[row][column])
                    var lines = cellLines[row][column - 1]
                    guard let index = lines.indices.reversed().first(where: {
                        dashless(lines[$0]).hasSuffix(mark) && lines[$0].count > mark.count
                    }) else { continue }
                    lines[index] = String(lines[index].dropLast(mark.count))
                    grid[row][column - 1] = joinLines(lines)
                }
            }
            placed += placeTable(grid, top: box.top)
        }

        for list in document.lists {
            let box = Box(list.boundingRegion.boundingBox)
            let ordered = list.items.contains { item in
                switch item.markerType {
                case .decimal, .decorativeDecimal, .compositeDecimal, .lowercaseLatin, .uppercaseLatin: return true
                default: return false
                }
            }
            let items = list.items.compactMap { item -> String? in
                var text = layer.text(of: item.content.text)
                guard !text.isEmpty else { return nil }
                let marker = item.markerString.cleaned
                if !marker.isEmpty, text.hasPrefix(marker) { text = String(text.dropFirst(marker.count)).cleaned }
                return stripBullet(text)
            }.filter { !$0.isEmpty }
            guard !items.isEmpty else { continue }
            claimed.append(box)
            placed.append(Placed(top: box.top, block: .list(items, ordered: ordered)))
        }

        var loose: [Paragraph] = []
        for paragraph in document.paragraphs {
            let whole = Box(paragraph.boundingRegion.boundingBox)
            if claimed.contains(where: { $0.contains(x: whole.midX, y: whole.midY) }) { continue }
            let lines = paragraph.lines.compactMap { line -> Line? in
                let (text, inText, points) = layer.read(line)
                guard inText, !text.isEmpty else { return nil }
                let box = Box(line.boundingBox)
                return Line(text: text, box: box, height: CGFloat(line.boundingBox.height),
                            charWidth: text.count >= 3 ? CGFloat(line.boundingBox.width) / CGFloat(text.count) : 0,
                            stroke: picture.stroke(in: box), points: points, isTitle: line.isTitle)
            }
            guard var kept = Paragraph(lines: lines), !kept.text.isEmpty else { continue }
            if lines.count == paragraph.lines.count { kept.box = whole }
            loose.append(kept)
        }
        placed += await arrange(loose, picture: picture)
    }
    return placed.sorted { $0.top < $1.top }
}

/// Per confrontare: tutti i trattini uguali, minuscole.
func dashless(_ text: String) -> String {
    String(text.lowercased().map { "–—−‐".contains($0) ? "-" : $0 })
}

/// Quanti caratteri occupa il pallino in testa alla riga, se c'è. Oltre ai pallini veri, quelli che Word esporta
/// con i caratteri dei font simbolo: "§ " (▪), "o " (◦), "Ø " (➢), "ü " (✓).
func bulletLength(_ text: String) -> Int? {
    let characters = Array(text)
    guard let first = characters.first else { return nil }
    let next = characters.count > 1 ? characters[1] : " "
    let after = characters.count > 2 ? characters[2] : " "
    if "•◦▪‣·●○■□➢►▶✓✔".contains(first) { return next == " " ? 2 : 1 }
    guard next == " " else { return nil }
    switch first {
    case "Ø", "ü", "\u{F0A7}", "\u{F0B7}", "\u{F0D8}", "\u{F0FC}": return 2
    case "§": return after.isNumber ? nil : 2          // "§ 3" è un paragrafo di legge, non un pallino
    case "o": return after.isUppercase ? 2 : nil       // "o Sold old machines"
    default: return nil
    }
}

/// Un pallino sicuro in mezzo al testo (" ▪ "): quelli dei font simbolo di Word sono già tradotti.
let inlineBullet = " ▪ "

func stripBullet(_ text: String) -> String {
    guard let length = bulletLength(text) else { return text }
    return String(text.dropFirst(length)).cleaned
}

/// Celle vuote che sulla pagina contengono qualcosa: un trattino, o un carattere isolato che il riconoscimento
/// della pagina intera ha saltato.
func fillEmptyCells(_ grid: inout [[String]], boxes: [[Box?]], picture: PageImage) async {
    guard let columnCount = grid.first?.count, columnCount > 0 else { return }
    let known = boxes.flatMap { $0 }.compactMap { $0 }
    guard !known.isEmpty else { return }
    let textHeight = known.map(\.height).sorted()[known.count / 2]
    var columns: [Box?] = (0..<columnCount).map { column in unionAll(boxes.compactMap { $0[column] }) }
    // Colonna senza nessun testo: tra la colonna prima e quella dopo.
    for column in 0..<columnCount where columns[column] == nil {
        let left = (0..<column).reversed().compactMap { columns[$0] }.first?.maxX ?? 0
        let right = ((column + 1)..<columnCount).compactMap { columns[$0] }.first?.minX ?? 1
        columns[column] = Box(minX: left, maxX: right, top: 0, bottom: 1)
    }
    for row in grid.indices {
        guard let band = unionAll(boxes[row].compactMap { $0 }) else { continue }
        for column in 0..<columnCount where grid[row][column].isEmpty {
            guard let span = columns[column] else { continue }
            // Mai oltre le celle piene accanto, nella stessa riga.
            let left = boxes[row][..<column].compactMap { $0 }.map(\.maxX).max() ?? 0
            let right = boxes[row][(column + 1)...].compactMap { $0 }.map(\.minX).min() ?? 1
            let area = Box(minX: max(span.minX, left) + 0.002, maxX: min(span.maxX, right) - 0.002, top: band.top, bottom: band.bottom)
            guard area.width > 0, let ink = picture.ink(in: area) else { continue }
            if ProcessInfo.processInfo.environment["FLIP_PDF_DEBUG"] != nil {
                FileHandle.standardError.write(Data("\ncella \(row),\(column) inchiostro \(ink)\n".utf8))
            }
            if picture.isDash(ink, textHeight: textHeight) {
                grid[row][column] = "–"
            } else if row > 0, ink.height <= textHeight * CGFloat(picture.height) * 1.6 {
                // Non nell'intestazione: lì le parole vicine si toccano e si leggerebbero due volte.
                grid[row][column] = await picture.read(ink, textHeight: textHeight)
                if ProcessInfo.processInfo.environment["FLIP_PDF_DEBUG"] != nil {
                    FileHandle.standardError.write(Data("  letto: '\(grid[row][column])'\n".utf8))
                }
            }
        }
    }
}

/// Ritocchi alle tabelle: intestazione su due righe, parola finita nella colonna accanto, righe di commento
/// in fondo (nel PDF dentro la tabella, nel testo originale paragrafi sotto).
func tidy(_ grid: [[String]]) -> (table: [[String]], after: [String]) {
    var rows = grid.filter { $0.contains { !$0.isEmpty } }
    guard rows.count >= 2, let columns = rows.first?.count, columns >= 2 else { return (rows, []) }
    let hasDigits: ([String]) -> Bool = { $0.contains { $0.contains { $0.isNumber } } }

    // "WIP max" / "ordini" su due righe: la seconda è senza numeri e la prima ha buchi.
    if rows.count >= 3, rows[0].contains(where: \.isEmpty), !hasDigits(rows[1]), hasDigits(rows[2]) {
        rows[0] = zip(rows[0], rows[1]).map { [$0, $1].filter { !$0.isEmpty }.joined(separator: " ") }
        rows.remove(at: 1)
    }
    // Intestazione vuota con dati sotto, e la vicina ha due parole: "FT Interferenza" → "FT" | "Interferenza".
    for column in 0..<columns where rows[0][column].isEmpty && rows.dropFirst().contains(where: { !$0[column].isEmpty }) {
        if column + 1 < columns, rows[0][column + 1].split(separator: " ").count >= 2 {
            var words = rows[0][column + 1].split(separator: " ")
            rows[0][column] = String(words.removeFirst())
            rows[0][column + 1] = words.joined(separator: " ")
        } else if column > 0, rows[0][column - 1].split(separator: " ").count >= 2 {
            var words = rows[0][column - 1].split(separator: " ")
            rows[0][column] = String(words.removeLast())
            rows[0][column - 1] = words.joined(separator: " ")
        }
    }
    // Riga a metà (prima cella vuota, quasi tutto vuoto): è l'inizio di una cella su più righe della riga sotto.
    var row = 1
    while row < rows.count {
        let filled = rows[row].filter { !$0.isEmpty }.count
        if rows[row][0].isEmpty, filled * 2 <= columns, row + 1 < rows.count {
            // L'ultima riga a metà resta: può continuare nella pagina dopo (si unisce in resolve).
            let target = row + 1
            if target >= 1 {
                for column in 0..<columns where !rows[row][column].isEmpty {
                    let parts = target > row ? [rows[row][column], rows[target][column]] : [rows[target][column], rows[row][column]]
                    rows[target][column] = parts.filter { !$0.isEmpty }.joined(separator: " ")
                }
                rows.remove(at: row)
                continue
            }
        }
        row += 1
    }
    // Righe finali con solo la prima cella, lunga: sono frasi, non dati.
    var after: [String] = []
    while rows.count > 2, let last = rows.last, last.dropFirst().allSatisfy(\.isEmpty),
          last[0].count >= 25, last[0].contains(" ") {
        after.insert(last[0], at: 0)
        rows.removeLast()
    }
    return (rows, after)
}

func placeTable(_ grid: [[String]], top: CGFloat) -> [Placed] {
    let (table, after) = tidy(grid)
    var placed = [Placed(top: top, block: .table(table))]
    for (index, text) in after.enumerated() {
        let paragraph = Paragraph(text: text, box: Box(minX: 0, maxX: 0, top: top, bottom: top), lineCount: 3,
                                  lineHeight: 0, charWidth: 0, isTitle: false)
        placed.append(Placed(top: top + 0.00001 * CGFloat(index + 1), block: .paragraph(paragraph)))
    }
    return placed
}

/// Paragrafi liberi: le righe allineate in colonne diventano tabelle (il riconoscimento a volte non le vede),
/// il resto resta paragrafo.
func arrange(_ paragraphs: [Paragraph], picture: PageImage) async -> [Placed] {
    guard !paragraphs.isEmpty else { return [] }
    let lineHeight = paragraphs.map(\.lineHeight).sorted()[paragraphs.count / 2]

    // Righe: paragrafi alla stessa altezza.
    var rows: [[Paragraph]] = []
    for paragraph in paragraphs.sorted(by: { $0.box.top < $1.box.top }) {
        if let index = rows.indices.last, let band = rowBox(rows[index]),
           paragraph.box.verticalOverlap(band) >= 0.5 * min(paragraph.box.height, band.height) {
            rows[index].append(paragraph)
        } else {
            rows.append([paragraph])
        }
    }
    rows = rows.map { $0.sorted { $0.box.minX < $1.box.minX } }

    // Intestazioni su più righe e paragrafi spezzati: righe attaccate si uniscono.
    var merged: [[Paragraph]] = []
    for row in rows {
        guard let last = merged.last, let lastBox = rowBox(last), let box = rowBox(row) else { merged.append(row); continue }
        let gap = box.top - lastBox.bottom
        if gap < 0.5 * lineHeight, last.count >= 2 || row.count >= 2 {
            merged[merged.count - 1] = mergeRows(last, row)
        } else if gap < 0.6 * lineHeight, last.count == 1, row.count == 1,
                  abs(last[0].box.minX - row[0].box.minX) < 0.012 {
            var joined = last[0]
            joined.text = joinLines([joined.text, row[0].text])
            joined.box = joined.box.union(row[0].box)
            joined.lineCount += row[0].lineCount
            joined.lines += row[0].lines
            merged[merged.count - 1] = [joined]
        } else {
            merged.append(row)
        }
    }

    var placed: [Placed] = []
    var index = 0
    while index < merged.count {
        var end = index
        while end < merged.count, merged[end].count >= 2 { end += 1 }
        let run = Array(merged[index..<end])
        if run.count >= 2 || (run.count == 1 && run[0].count >= 3) {
            if let table = await buildTable(run, picture: picture, lineHeight: lineHeight) {
                placed += placeTable(table, top: rowBox(run[0])!.top)
                index = end
                continue
            }
        }
        for paragraph in merged[index] {
            placed.append(Placed(top: paragraph.box.top, block: .paragraph(paragraph)))
        }
        index += 1
    }
    return placed
}

func rowBox(_ row: [Paragraph]) -> Box? {
    unionAll(row.map(\.box))
}

func unionAll(_ boxes: [Box]) -> Box? {
    guard var result = boxes.first else { return nil }
    for box in boxes.dropFirst() { result = result.union(box) }
    return result
}

func mergeRows(_ upper: [Paragraph], _ lower: [Paragraph]) -> [Paragraph] {
    var result = upper
    for paragraph in lower {
        if let index = result.indices.max(by: { result[$0].box.horizontalOverlap(paragraph.box) < result[$1].box.horizontalOverlap(paragraph.box) }),
           result[index].box.horizontalOverlap(paragraph.box) > 0 {
            let above = paragraph.box.top < result[index].box.top
            result[index].text = joinLines(above ? [paragraph.text, result[index].text] : [result[index].text, paragraph.text])
            result[index].lines = above ? paragraph.lines + result[index].lines : result[index].lines + paragraph.lines
            result[index].box = result[index].box.union(paragraph.box)
        } else {
            result.append(paragraph)
        }
    }
    return result.sorted { $0.box.minX < $1.box.minX }
}

func buildTable(_ rows: [[Paragraph]], picture: PageImage, lineHeight: CGFloat) async -> [[String]]? {
    // Colonne: intervalli orizzontali delle celle che si sovrappongono.
    var bands: [(minX: CGFloat, maxX: CGFloat)] = []
    for box in rows.flatMap({ $0 }).map(\.box).sorted(by: { $0.minX < $1.minX }) {
        if let last = bands.indices.last, box.minX <= bands[last].maxX {
            bands[last].maxX = max(bands[last].maxX, box.maxX)
        } else {
            bands.append((box.minX, box.maxX))
        }
    }
    guard bands.count >= 2 else { return nil }
    var grid: [[String]] = []
    var boxes: [[Box?]] = []
    for row in rows {
        var cells = [String](repeating: "", count: bands.count)
        var cellBoxes = [Box?](repeating: nil, count: bands.count)
        for paragraph in row {
            guard let column = bands.firstIndex(where: { paragraph.box.midX >= $0.minX && paragraph.box.midX <= $0.maxX }) else { continue }
            cells[column] = cells[column].isEmpty ? paragraph.text : cells[column] + " " + paragraph.text
            cellBoxes[column] = cellBoxes[column].map { $0.union(paragraph.box) } ?? paragraph.box
        }
        grid.append(cells)
        boxes.append(cellBoxes)
    }
    await fillEmptyCells(&grid, boxes: boxes, picture: picture)
    return grid
}

// MARK: Titoli e continuità tra le pagine

/// Intestazioni e piè di pagina ripetuti ("Operations Management 2021-2022 by …") e numeri di pagina: righe nei
/// margini che tornano uguali (a parte i numeri) su più pagine.
func dropRunningLines(_ pages: [[Placed]]) -> [[Placed]] {
    func margin(_ paragraph: Paragraph) -> Bool { paragraph.box.bottom <= 0.1 || paragraph.box.top >= 0.9 }
    func key(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "\\d+", with: "#", options: .regularExpression)
            .filter { !$0.isWhitespace }
    }
    let pageNumber = try! NSRegularExpression(pattern: "^[-–—\\s]*(page|pagina|pag\\.?|p\\.)?\\s*\\d{1,4}(\\s*(/|of|di|de|von)\\s*\\d{1,4})?[-–—\\s]*$",
                                              options: .caseInsensitive)
    var counts: [String: Int] = [:]
    for page in pages {
        var seen = Set<String>()
        for case .paragraph(let paragraph) in page.map(\.block) where margin(paragraph) && paragraph.lineCount <= 2 {
            seen.insert(key(paragraph.text))
        }
        for key in seen { counts[key, default: 0] += 1 }
    }
    let repeats = max(3, pages.count / 5)
    let running = counts.filter { $0.value >= repeats }.map(\.key)
    return pages.map { page in
        page.filter { placed in
            guard case .paragraph(let paragraph) = placed.block, margin(paragraph), paragraph.lineCount <= 2 else { return true }
            let text = paragraph.text
            if pageNumber.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return false }
            let own = key(text)
            // Anche quando un'immagine ne copre un pezzo: "Operations Management 2021-2022 by A".
            return !running.contains { $0 == own || (own.count >= 12 && ($0.hasPrefix(own) || similarity($0, own) >= 0.85)) }
        }
    }
}

/// Numerazione in testa ("3.11. POTENTIAL CURVE", "2.3.6–2.3.7 Setup"): quanti livelli ha.
func numberingDepth(_ text: String) -> Int? {
    guard let match = text.range(of: "^\\d{1,2}(\\.\\d{1,2})*\\.?(?=[\\s–-])", options: .regularExpression) else { return nil }
    return text[match].split(separator: ".").count
}

/// Un titolo è fatto soprattutto di lettere e non è una voce d'elenco, un pezzo di frase o una formula.
func couldBeHeading(_ text: String) -> Bool {
    let visible = text.filter { !$0.isWhitespace }
    let letters = visible.filter(\.isLetter).count
    guard letters >= 3, letters * 2 >= visible.count else { return false }
    guard bulletLength(text) == nil, let last = text.last, !",;".contains(last) else { return false }
    if numberingDepth(text) == nil, text.contains(where: { "=*+<>≤≥^".contains($0) }) { return false }
    return true
}

/// Il numero di una sezione letto a parte ("3.10." | "IMPROVING OPERATIONS …"): torna davanti al suo titolo,
/// cioè al paragrafo alla stessa altezza.
func attachNumbers(_ page: [Placed]) -> [Placed] {
    var page = page
    var index = 0
    while index < page.count {
        guard case .paragraph(let number) = page[index].block, number.lineCount == 1,
              number.text.range(of: "^\\d{1,2}(\\.\\d{1,2})*\\.?$", options: .regularExpression) != nil else { index += 1; continue }
        let neighbours = [index + 1, index - 1].filter { page.indices.contains($0) }
        guard let target = neighbours.first(where: { other in
            guard case .paragraph(let title) = page[other].block, let line = title.lines.first ?? Optional(Line(
                text: title.text, box: title.box, height: 0, charWidth: 0, stroke: 0, points: nil, isTitle: false)) else { return false }
            return line.box.minX > number.box.minX && line.box.verticalOverlap(number.box) >= 0.5 * min(line.box.height, number.box.height)
        }), case .paragraph(var title) = page[target].block else { index += 1; continue }
        // Il titolo ha già il suo numero: quello a parte è un doppione.
        if title.text.hasPrefix(number.text) { page.remove(at: index); continue }
        title.text = number.text + " " + title.text
        if !title.lines.isEmpty {
            title.lines[0].text = number.text + " " + title.lines[0].text
            title.lines[0].box = title.lines[0].box.union(number.box)
        }
        title.box = title.box.union(number.box)
        page[target] = Placed(top: min(page[target].top, page[index].top), block: .paragraph(title))
        page.remove(at: index)
    }
    return page
}

func resolve(_ read: [[Placed]]) -> [Block] {
    let cleaned = dropRunningLines(read).map(attachNumbers)
    func median(_ values: [CGFloat]) -> CGFloat { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
    func paragraphs(_ pages: [[Placed]]) -> [Paragraph] {
        pages.flatMap { $0 }.compactMap { placed -> Paragraph? in
            if case .paragraph(let paragraph) = placed.block { return paragraph }
            return nil
        }
    }

    // Misure del testo normale: spessore dei tratti e dimensione del carattere nel file.
    let bodyLines = paragraphs(cleaned).flatMap(\.lines).filter { $0.text.count >= 20 }
    let bodyStroke = median(bodyLines.map(\.stroke).filter { $0 > 0 })
    let bodyPoints = median(bodyLines.compactMap(\.points))
    func isBold(_ line: Line, _ factor: CGFloat = 1.13) -> Bool { bodyStroke > 0 && line.stroke >= bodyStroke * factor }
    func isBold(_ paragraph: Paragraph, _ factor: CGFloat = 1.13) -> Bool {
        !paragraph.lines.isEmpty && paragraph.lines.allSatisfy { isBold($0, factor) }
    }
    /// Un titolo numerato basta che sia un po' più spesso del testo ("2.5. INNOVATIVE APPROACH").
    func headingWeight(_ line: Line) -> Bool {
        isBold(line) || (numberingDepth(line.text) != nil && isBold(line, 1.06))
            || (bodyPoints > 0 && (line.points ?? 0) >= bodyPoints * 1.15)
    }

    // Riga in grassetto in testa a un paragrafo normale ("3.11. POTENTIAL CURVE" + testo): si stacca.
    let pages = cleaned.map { page in
        page.flatMap { placed -> [Placed] in
            // La prima riga finisce prima delle altre (dopo c'è un a capo vero) ed è più marcata di quelle sotto.
            guard case .paragraph(let paragraph) = placed.block, paragraph.lines.count >= 2,
                  joinLines(paragraph.lines.map(\.text)) == paragraph.text,
                  let first = paragraph.lines.first, first.text.count <= 100, couldBeHeading(first.text), headingWeight(first),
                  let widest = paragraph.lines.dropFirst().map(\.box.width).max(),
                  // Un titolo numerato può occupare tutta la riga ("3.7. OPERATIONS STRATEGY SHOULD GUIDE …").
                  first.box.width < widest * 0.75 || (numberingDepth(first.text) != nil
                    && first.stroke >= median(paragraph.lines.dropFirst().map(\.stroke)) * 1.08),
                  first.stroke >= median(paragraph.lines.dropFirst().map(\.stroke)) * 1.05
                    || (first.points ?? 0) >= (paragraph.lines.dropFirst().compactMap(\.points).max() ?? .infinity) * 1.1,
                  let head = Paragraph(lines: [paragraph.lines[0]]), let rest = Paragraph(lines: Array(paragraph.lines.dropFirst()))
            else { return [placed] }
            return [Placed(top: placed.top, block: .paragraph(head)), Placed(top: placed.top + 0.000001, block: .paragraph(rest))]
        }
    }

    let all = paragraphs(pages)
    let body = all.filter { $0.text.count >= 40 && $0.charWidth > 0 }
    let reference = body.isEmpty ? all.filter { $0.charWidth > 0 } : body
    let bodyWidth = median(reference.map(\.charWidth))
    let bodyHeight = median(reference.map(\.lineHeight))

    /// La dimensione nel file, se tutte le righe ce l'hanno.
    func points(_ paragraph: Paragraph) -> CGFloat? {
        let values = paragraph.lines.compactMap(\.points)
        return bodyPoints > 0 && !paragraph.lines.isEmpty && values.count == paragraph.lines.count ? median(values) : nil
    }
    func score(_ paragraph: Paragraph) -> CGFloat {
        if let points = points(paragraph) { return points / bodyPoints }
        guard bodyWidth > 0, bodyHeight > 0, paragraph.charWidth > 0 else { return 1 }
        return (paragraph.charWidth / bodyWidth + paragraph.lineHeight / bodyHeight) / 2
    }
    func isShort(_ paragraph: Paragraph) -> Bool {
        paragraph.lineCount <= 2 && paragraph.text.count >= 2 && paragraph.text.count <= 160 && couldBeHeading(paragraph.text)
    }
    func isHeading(_ paragraph: Paragraph) -> Bool {
        guard isShort(paragraph) else { return false }
        if score(paragraph) >= 1.15 { return true }
        // Numerato e marcato, della dimensione del testo: una sezione ("3.11. POTENTIAL CURVE"). Con un livello
        // solo ("1. Material flow") è una voce numerata in grassetto.
        if let depth = numberingDepth(paragraph.text), depth >= 2, paragraph.lines.allSatisfy(headingWeight) { return true }
        // Con la dimensione vera del file l'impressione del riconoscimento non serve.
        return points(paragraph) == nil && paragraph.isTitle
    }
    let headings = all.filter(isHeading)
    let typical = median(headings.map(score))
    // Titoli numerati: il livello viene dalla numerazione ("4." sopra "3.11."), a partire da "##".
    let topDepth = headings.compactMap { numberingDepth($0.text) }.min() ?? 1

    var blocks: [Block] = []
    var seenHeading = false
    for page in pages {
        for (position, placed) in page.enumerated() {
            switch placed.block {
            case .paragraph(let paragraph) where isHeading(paragraph):
                let value = score(paragraph)
                let level: Int
                if let depth = numberingDepth(paragraph.text) {
                    level = min(6, 2 + depth - topDepth)
                } else {
                    level = !seenHeading && (value >= typical * 1.08 || paragraph.isTitle) ? 1 : value < typical * 0.88 ? 3 : 2
                }
                seenHeading = true
                blocks.append(.heading(paragraph.text, level: level))
            case .paragraph(var paragraph) where isShort(paragraph) && isBold(paragraph):
                // Riga in grassetto della dimensione del testo ("WHAT HAPPENED 7 YEARS AGO?"): resta grassetto.
                paragraph.bold = true
                blocks.append(.paragraph(paragraph))
            case .paragraph(let paragraph):
                // "• testo" non riconosciuto come elenco, anche in mezzo a un paragrafo ("… investment. ▪ Replaced
                // machines ▪ Bought …"): da lì in poi sono voci.
                var pieces = paragraph.text.components(separatedBy: inlineBullet)
                var lead = bulletLength(paragraph.text) == nil ? pieces.removeFirst() : ""
                if bulletLength(paragraph.text) != nil, !pieces.isEmpty { pieces[0] = stripBullet(pieces[0]) }
                lead = lead.trimmingCharacters(in: .whitespaces)
                if !lead.isEmpty {
                    var head = paragraph
                    head.text = lead
                    blocks.append(pieces.isEmpty ? placed.block : .paragraph(head))
                }
                let items = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !items.isEmpty else { break }
                if lead.isEmpty, case .list(let earlier, let ordered) = blocks.last {
                    blocks[blocks.count - 1] = .list(earlier + items, ordered: ordered)
                } else {
                    blocks.append(.list(items, ordered: false))
                }
            case .table(let rows):
                // Tabella che prosegue dalla pagina prima: l'intestazione ripetuta non si duplica.
                if position == 0, case .table(let previous) = blocks.last, previous.first?.count == rows.first?.count,
                   let header = previous.first, let repeated = rows.first {
                    let same = zip(header, repeated).allSatisfy { similarity($0, $1) >= 0.8 }
                    var earlier = previous
                    var later = same ? Array(rows.dropFirst()) : rows
                    // Cella spezzata dal cambio pagina: la mezza riga in fondo va in testa alla prima riga dopo.
                    if let partial = earlier.last, isPartial(partial), earlier.count > 1, let first = later.first {
                        later[0] = zip(partial, first).map { [$0, $1].filter { !$0.isEmpty }.joined(separator: " ") }
                        earlier.removeLast()
                    }
                    blocks[blocks.count - 1] = .table(earlier + later)
                } else {
                    blocks.append(.table(rows))
                }
            default:
                blocks.append(placed.block)
            }
        }
    }
    // Mezza riga rimasta in fondo a una tabella che non continua: appartiene alla riga sopra.
    return blocks.map { block in
        guard case .table(var rows) = block, rows.count > 2, let partial = rows.last, isPartial(partial) else { return block }
        rows.removeLast()
        rows[rows.count - 1] = zip(rows[rows.count - 1], partial).map { [$0, $1].filter { !$0.isEmpty }.joined(separator: " ") }
        return .table(rows)
    }
}

func isPartial(_ row: [String]) -> Bool {
    row.first?.isEmpty == true && row.filter { !$0.isEmpty }.count * 2 <= row.count
}

// MARK: Scrittura

func markdown(_ blocks: [Block]) -> String {
    func cell(_ text: String) -> String { text.replacingOccurrences(of: "|", with: "\\|") }
    var parts: [String] = []
    for block in blocks {
        switch block {
        case .heading(let text, let level):
            parts.append(String(repeating: "#", count: level) + " " + text)
        case .paragraph(let paragraph):
            // "#" o ">" in testa a un paragrafo diventerebbero un titolo o una citazione.
            let text = paragraph.text.first.map { "#>".contains($0) } == true ? "\\" + paragraph.text : paragraph.text
            parts.append(paragraph.bold ? "**" + text + "**" : text)
        case .list(let items, let ordered):
            parts.append(items.enumerated().map { ordered ? "\($0.offset + 1). \($0.element)" : "- \($0.element)" }.joined(separator: "\n"))
        case .table(let rows):
            guard let columns = rows.map(\.count).max(), columns > 0 else { continue }
            let padded = rows.map { $0 + [String](repeating: "", count: columns - $0.count) }
            var lines = ["| " + padded[0].map(cell).joined(separator: " | ") + " |",
                         "|" + [String](repeating: "---|", count: columns).joined()]
            lines += padded.dropFirst().map { "| " + $0.map(cell).joined(separator: " | ") + " |" }
            parts.append(lines.joined(separator: "\n"))
        }
    }
    return parts.joined(separator: "\n\n") + "\n"
}

func plainText(_ blocks: [Block]) -> String {
    var parts: [String] = []
    for block in blocks {
        switch block {
        case .heading(let text, _): parts.append(text)
        case .paragraph(let paragraph): parts.append(paragraph.text)
        case .list(let items, let ordered):
            parts.append(items.enumerated().map { ordered ? "\($0.offset + 1). \($0.element)" : "• \($0.element)" }.joined(separator: "\n"))
        case .table(let rows): parts.append(rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
        }
    }
    return parts.joined(separator: "\n\n") + "\n"
}

func html(_ blocks: [Block], title: String) -> String {
    func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    var body: [String] = []
    for block in blocks {
        switch block {
        case .heading(let text, let level): body.append("<h\(level)>\(escape(text))</h\(level)>")
        case .paragraph(let paragraph):
            body.append(paragraph.bold ? "<p><strong>\(escape(paragraph.text))</strong></p>" : "<p>\(escape(paragraph.text))</p>")
        case .list(let items, let ordered):
            let tag = ordered ? "ol" : "ul"
            body.append("<\(tag)>" + items.map { "<li>\(escape($0))</li>" }.joined() + "</\(tag)>")
        case .table(let rows):
            guard let header = rows.first else { continue }
            var table = "<table>\n<thead><tr>" + header.map { "<th>\(escape($0))</th>" }.joined() + "</tr></thead>\n<tbody>\n"
            table += rows.dropFirst().map { "<tr>" + $0.map { "<td>\(escape($0))</td>" }.joined() + "</tr>" }.joined(separator: "\n")
            body.append(table + "\n</tbody>\n</table>")
        }
    }
    return """
    <!DOCTYPE html>
    <html><head><meta charset="utf-8"><title>\(escape(title))</title>
    <style>body{font-family:-apple-system,system-ui,sans-serif;max-width:52em;margin:2em auto;line-height:1.5}table{border-collapse:collapse}th,td{border:1px solid #ccc;padding:.3em .6em;text-align:left}</style>
    </head><body>
    \(body.joined(separator: "\n"))
    </body></html>

    """
}

// MARK: Avvio

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fail("Uso: flip-pdf <input.pdf> <output> <md|txt|html>") }
let input = URL(fileURLWithPath: arguments[1])
let output = URL(fileURLWithPath: arguments[2])
let format = arguments[3].lowercased()
guard ["md", "markdown", "txt", "html", "htm"].contains(format) else { fail("Formato non supportato: \(format)") }
guard let pdf = PDFDocument(url: input) else { fail("Impossibile aprire il PDF.") }
if pdf.isLocked { fail("Il PDF è protetto da password.") }
guard pdf.pageCount > 0 else { fail("PDF senza pagine.") }

let finished = DispatchSemaphore(value: 0)
var status: Int32 = 0
// Priorità "utility": macOS dà la precedenza alle altre app e preferisce i core a basso consumo.
Task.detached(priority: .utility) {
    do {
        // Due pagine alla volta: circa il doppio della velocità con meno di due core occupati (227 pagine in ~50 s
        // invece di ~95 s; con tre si arriva a ~35 s ma a più di due core e mezzo). FLIP_PDF_PARALLEL lo cambia.
        let count = pdf.pageCount
        var read = [[Placed]?](repeating: nil, count: count)
        try await withThrowingTaskGroup(of: (Int, [Placed]).self) { group in
            var next = 0, done = 0
            func start() {
                while next < count {
                    let index = next
                    next += 1
                    if let page = withPDFKit({ pdf.page(at: index) }) {
                        group.addTask(priority: .utility) { (index, try await readPage(page)) }
                        return
                    }
                }
            }
            let parallel = Int(ProcessInfo.processInfo.environment["FLIP_PDF_PARALLEL"] ?? "") ?? 2
            for _ in 0..<min(max(1, parallel), count) { start() }
            while let (index, placed) = try await group.next() {
                read[index] = placed
                done += 1
                // Una riga per pagina: FLIP legge l'avanzamento riga per riga.
                FileHandle.standardError.write(Data("\(Int(Double(done) / Double(count) * 95))%\n".utf8))
                start()
            }
        }
        let pages = read.compactMap { $0 }
        let blocks = resolve(pages)
        let text: String
        switch format {
        case "txt": text = plainText(blocks)
        case "html", "htm": text = html(blocks, title: input.deletingPathExtension().lastPathComponent)
        default: text = markdown(blocks)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { fail("Nessun testo trovato nel PDF.") }
        try text.write(to: output, atomically: true, encoding: .utf8)
        FileHandle.standardError.write(Data("100%\n".utf8))
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        status = 1
    }
    finished.signal()
}
finished.wait()
exit(status)
