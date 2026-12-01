using System.IO;
using Flip.Core;
using Flip.Routing;

namespace Flip.Engines;

/// <summary>
/// Documenti Office in PDF con Microsoft Office per Mac, se installato: il PDF esce da "Salva come PDF"
/// di Word, quindi impaginazione, caratteri e pagine restano identici all'originale.
/// Ha la precedenza su LibreOffice, che a sua volta precede il convertitore interno (che ricompone il testo).
/// </summary>
public sealed class MacOfficeEngine : IConversionEngine
{
    public string Id => "msoffice_mac";
    public string DisplayName => "Microsoft Office (Mac)";
    public bool IsExternal => true;

    sealed record OfficeApp(string Name, string BundlePath, string[] Sources, string Script);

    static readonly OfficeApp[] Apps =
    [
        new("Microsoft Word", "/Applications/Microsoft Word.app", ["docx", "doc", "dotx", "rtf", "odt"], """
            on run argv
                set inPath to item 1 of argv
                set outPath to item 2 of argv
                set wasRunning to application "Microsoft Word" is running
                with timeout of 600 seconds
                    tell application "Microsoft Word"
                        open POSIX file inPath
                        save as active document file name outPath file format format PDF
                        close active document saving no
                        if not wasRunning then quit saving no
                    end tell
                end timeout
            end run
            """),
        // Excel e PowerPoint arriveranno con lo stesso accesso alla cartella di lavoro, dopo averli provati.
    ];

    readonly List<ConversionEdge> edges = [];

    /// <summary>~/Library/Application Support/FLIP/Office: cartella di lavoro temporanea per le conversioni con Office.</summary>
    internal static string WorkRoot => Path.Combine(SettingsStore.DataDirectory, "Office");

    public MacOfficeEngine()
    {
        if (!OperatingSystem.IsMacOS()) return;
        foreach (var app in Apps.Where(app => Directory.Exists(app.BundlePath)))
            foreach (string source in app.Sources)
                // Costo più basso di LibreOffice (10) e del convertitore interno: è l'unico che usa il programma originale.
                edges.Add(new ConversionEdge(source, "pdf", Id, 4));
    }

    public IReadOnlyList<ConversionEdge> SupportedEdges => edges;

    public bool IsAvailable(FlipSettings settings) =>
        OperatingSystem.IsMacOS() && Apps.Any(app => Directory.Exists(app.BundlePath));

    static OfficeApp? AppFor(string extension) =>
        Apps.FirstOrDefault(app => app.Sources.Contains(extension, StringComparer.OrdinalIgnoreCase) && Directory.Exists(app.BundlePath));

    /// <summary>"Relazione.docx" diventa "~$Relazione.docx": un nome che Word può aprire e scrivere senza chiedere accesso.</summary>
    internal static string SandboxName(string fileName) => "~$" + fileName;

    public async Task<EngineExecutionResult> ConvertAsync(ConversionContext context)
    {
        ArgumentNullException.ThrowIfNull(context);
        string source = (context.SourceExtension ?? Path.GetExtension(context.InputFilePath)).TrimStart('.').ToLowerInvariant();
        if (AppFor(source) is not { } app)
            return new(false, "", Loc.F("Nessun programma Office per i file {0}.", "No Office app for {0} files.", source.ToUpperInvariant()));
        if (!File.Exists(context.InputFilePath))
            return new(false, "", Loc.F("File non trovato: {0}", "File not found: {0}", context.InputFilePath));

        // Office è in sandbox: può scrivere solo nelle cartelle a cui l'utente gli ha dato accesso. Si lavora sempre
        // nella stessa cartella di FLIP, così Word chiede "Grant File Access" una volta sola e poi se lo ricorda.
        // I nomi iniziano con "~$" (come i file di blocco di Word, che può aprire ovunque): l'originale si apre
        // senza richieste anche prima del permesso.
        string id = Guid.NewGuid().ToString("N")[..12];
        string input = Path.Combine(WorkRoot, SandboxName(id + "-" + Path.GetFileName(context.InputFilePath)));
        string output = Path.Combine(WorkRoot, SandboxName(id + "-" + Path.GetFileNameWithoutExtension(context.InputFilePath) + ".pdf"));
        string script = Path.Combine(Path.GetTempPath(), "flip-office-" + id + ".applescript");
        try
        {
            Directory.CreateDirectory(WorkRoot);
            File.Copy(context.InputFilePath, input);
            await File.WriteAllTextAsync(script, app.Script, context.CancellationToken).ConfigureAwait(false);
            context.Progress?.Report(0.2);

            var (exitCode, _, stderr) = await CliResolver.RunProcessAsync("/usr/bin/osascript", [script, input, output],
                WorkRoot, context.CancellationToken, timeoutSeconds: 660).ConfigureAwait(false);

            if (exitCode != 0 || !File.Exists(output) || new FileInfo(output).Length == 0)
            {
                // -1743: l'utente non ha (ancora) permesso a FLIP di comandare l'app Office.
                if (stderr.Contains("-1743", StringComparison.Ordinal))
                    return new(false, "", Loc.F(
                        "Consenti a FLIP di usare {0}: Impostazioni di Sistema → Privacy e sicurezza → Automazione.",
                        "Allow FLIP to use {0}: System Settings → Privacy & Security → Automation.", app.Name));
                // -1712: Word è rimasto fermo, di solito sulla richiesta di accesso alla cartella.
                if (stderr.Contains("-1712", StringComparison.Ordinal))
                    return new(false, "", Loc.F(
                        "{0} non ha risposto. Se chiede l'accesso alla cartella \"Office\", scegli Select… e poi Grant Access, poi riprova.",
                        "{0} did not respond. If it asks for access to the \"Office\" folder, choose Select… then Grant Access, and try again.",
                        app.Name));
                return new(false, "", Loc.F("{0} non ha creato il PDF. ({1})", "{0} did not create the PDF. ({1})",
                    app.Name, stderr.Trim()));
            }

            string? folder = Path.GetDirectoryName(context.OutputFilePath);
            if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
            File.Move(output, context.OutputFilePath, overwrite: true);
            context.Progress?.Report(1.0);
            return new(true, context.OutputFilePath, null, new FileInfo(context.OutputFilePath).Length);
        }
        catch (OperationCanceledException)
        {
            return new(false, "", Loc.T("Conversione annullata.", "Conversion cancelled."));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return new(false, "", Loc.F("{0}: {1}", "{0}: {1}", app.Name, ex.Message));
        }
        finally
        {
            foreach (string leftover in new[] { input, output, script })
                try { File.Delete(leftover); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }
}
