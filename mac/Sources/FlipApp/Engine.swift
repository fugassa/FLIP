import Foundation

/// Formato di uscita proposto dal motore per i file scelti.
struct TargetFormat: Codable, Hashable, Identifiable {
    let extensionName: String
    let name: String
    let category: String
    var id: String { extensionName }

    enum CodingKeys: String, CodingKey {
        case extensionName = "extension", name, category
    }
}

struct TargetsReply: Codable {
    let files: [String]
    let formats: [TargetFormat]
}

struct ConversionReply: Codable {
    let source: String
    let format: String
    let success: Bool
    let outputs: [String]
    let error: String?
    let warning: String?
}

enum EngineError: LocalizedError {
    case missing
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .missing: return "Motore di conversione non trovato. Ricostruisci l'app con mac/build-app.sh."
        case .failed(let message): return message
        }
    }
}

/// Avvia il motore "flip" incluso nell'app e ne legge il JSON. Ogni chiamata è un processo separato:
/// se una conversione si blocca o va in errore, l'app resta aperta.
enum Engine {
    /// Dentro FLIP.app: Contents/Resources/engine/Flip.Mac. In sviluppo si può indicare con FLIP_ENGINE.
    static var executable: URL? {
        let fileManager = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["FLIP_ENGINE"], fileManager.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("engine/Flip.Mac"),
           fileManager.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        return nil
    }

    static func targets(for files: [URL]) async throws -> TargetsReply {
        let data = try await run(["targets"] + files.map(\.path), progress: nil)
        return try JSONDecoder().decode(TargetsReply.self, from: data)
    }

    static func convert(_ files: [URL], to format: String, progress: @escaping (Double) -> Void) async throws -> [ConversionReply] {
        let data = try await run(["convert", format] + files.map(\.path), progress: progress)
        return try JSONDecoder().decode([ConversionReply].self, from: data)
    }

    /// Esegue il motore. Lo stdout è JSON; lo stderr porta l'avanzamento ("\r 42%") o il messaggio d'errore.
    private static func run(_ arguments: [String], progress: ((Double) -> Void)?) async throws -> Data {
        guard let executable else { throw EngineError.missing }
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors

            var errorText = ""
            let lock = NSLock()
            errors.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
                lock.lock(); errorText += text; lock.unlock()
                // L'ultimo "NN%" del blocco è l'avanzamento corrente.
                if let progress,
                   let match = text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).last(where: { $0.contains("%") }),
                   let value = Double(match.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) {
                    progress(min(max(value / 100, 0), 1))
                }
            }

            var collected = Data()
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty { lock.lock(); collected.append(chunk); lock.unlock() }
            }

            process.terminationHandler = { finished in
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                let rest = output.fileHandleForReading.readDataToEndOfFile()
                lock.lock(); collected.append(rest); let data = collected; let message = errorText; lock.unlock()
                // Il convert esce con 1 anche quando restituisce un JSON con l'errore del singolo file.
                if !data.isEmpty, (try? JSONSerialization.jsonObject(with: data)) != nil {
                    continuation.resume(returning: data)
                } else {
                    let cleaned = message.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty && !$0.hasSuffix("%") }
                        .joined(separator: "\n")
                    continuation.resume(throwing: EngineError.failed(cleaned.isEmpty ? "Il motore è uscito con codice \(finished.terminationStatus)." : cleaned))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
