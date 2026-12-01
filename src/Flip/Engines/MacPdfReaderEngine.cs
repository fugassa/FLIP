using System.IO;
using Flip.Core;
using Flip.Routing;

namespace Flip.Engines;

/// <summary>
/// PDF in Markdown, testo o HTML con il riconoscimento documenti di macOS 26 (programma flip-pdf dentro FLIP.app):
/// titoli, elenchi e tabelle restano tali, e funziona anche quando il testo del PDF è disegnato o scansionato.
/// Precede il convertitore interno, che estrae solo il testo grezzo.
/// </summary>
public sealed class MacPdfReaderEngine : IConversionEngine
{
    public string Id => "pdf_reader_mac";
    public string DisplayName => "Lettura documenti macOS";
    public bool IsExternal => false;

    readonly List<ConversionEdge> edges = [];

    /// <summary>FLIP.app/Contents/MacOS/flip-pdf, accanto all'app; in sviluppo si può indicare con FLIP_PDF_READER.</summary>
    internal static string? Helper
    {
        get
        {
            if (Environment.GetEnvironmentVariable("FLIP_PDF_READER") is { Length: > 0 } custom && File.Exists(custom)) return custom;
            string bundled = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "MacOS", "flip-pdf"));
            return File.Exists(bundled) ? bundled : null;
        }
    }

    public MacPdfReaderEngine()
    {
        if (!OperatingSystem.IsMacOSVersionAtLeast(26) || Helper is null) return;
        foreach (string target in new[] { "md", "txt", "html" })
            edges.Add(new ConversionEdge("pdf", target, Id, 4));
    }

    public IReadOnlyList<ConversionEdge> SupportedEdges => edges;

    public bool IsAvailable(FlipSettings settings) => OperatingSystem.IsMacOSVersionAtLeast(26) && Helper is not null;

    public async Task<EngineExecutionResult> ConvertAsync(ConversionContext context)
    {
        ArgumentNullException.ThrowIfNull(context);
        if (Helper is not { } helper)
            return new(false, "", Loc.T("Lettore PDF di macOS non trovato.", "macOS PDF reader not found."));
        string format = Path.GetExtension(context.OutputFilePath).TrimStart('.').ToLowerInvariant();
        string? folder = Path.GetDirectoryName(context.OutputFilePath);
        if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
        context.Progress?.Report(0.05);
        // flip-pdf scrive "NN%" a ogni pagina: la ruota avanza con le pagine lette. Il tempo massimo vale tra una
        // pagina e l'altra (la prima può attendere che macOS prepari il riconoscimento del testo), non per tutto il PDF.
        var (exitCode, _, stderr) = await CliResolver.RunProcessAsync(helper, [context.InputFilePath, context.OutputFilePath, format],
            folder ?? Path.GetTempPath(), context.CancellationToken, timeoutSeconds: 600, context.Progress, idleTimeout: true).ConfigureAwait(false);
        if (exitCode != 0 || !File.Exists(context.OutputFilePath))
        {
            string message = string.Join(' ', stderr.Split('\r', '\n').Where(l => l.Trim().Length > 0 && !l.Trim().EndsWith('%')));
            return new(false, "", message.Length > 0 ? message : Loc.T("Lettura del PDF non riuscita.", "PDF reading failed."));
        }
        context.Progress?.Report(1.0);
        return new(true, context.OutputFilePath, null, new FileInfo(context.OutputFilePath).Length);
    }
}
