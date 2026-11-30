using System.IO;
using System.Text.Encodings.Web;
using System.Text.Json;
using Flip.Core;
using Flip.Engines;
using Flip.Routing;

namespace Flip.Mac;

/// <summary>
/// Riga di comando di FLIP per macOS. Usa lo stesso percorso della ruota di Windows: stesse regole sui file,
/// stesso pianificatore, stessa pubblicazione degli output. L'uscita è JSON, pensata per l'app Mac.
/// </summary>
internal static class Program
{
    static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    static async Task<int> Main(string[] args)
    {
        try
        {
            // --settings-dir <cartella>: impostazioni separate da quelle dell'utente (test, uso portatile).
            string? settingsDirectory = null;
            int custom = Array.IndexOf(args, "--settings-dir");
            if (custom >= 0)
            {
                if (custom + 1 >= args.Length) throw new ArgumentException("--settings-dir richiede una cartella.");
                settingsDirectory = Path.GetFullPath(args[custom + 1]);
                Directory.CreateDirectory(settingsDirectory);
                SettingsStore.UseTestDirectory(settingsDirectory);
                args = [.. args[..custom], .. args[(custom + 2)..]];
            }

            switch (args.FirstOrDefault())
            {
                case "targets" when args.Length >= 2:
                    return Targets(Files(args[1..]));
                case "convert" when args.Length >= 3:
                    return await Convert(args[1], Files(args[2..]));
                case "engines":
                    return Engines();
                case "install" when args.Length == 2:
                    return await Install(args[1]);
                case "settings":
                    var current = SettingsStore.Current.CreateSnapshot();
                    Console.WriteLine(JsonSerializer.Serialize(new
                    {
                        path = settingsDirectory is null ? SettingsStore.SettingsFilePath : Path.Combine(settingsDirectory, "settings.json"),
                        outputDirectoryMode = current.OutputDirectoryMode.ToString(),
                        conflictPolicy = current.ConflictPolicy.ToString(),
                        replaceOriginalToTrash = current.ReplaceOriginalToRecycleBin
                    }, Json));
                    return 0;
                case "version" or "--version":
                    Console.WriteLine("FLIP " + typeof(Program).Assembly.GetName().Version?.ToString(3) + " (macOS)");
                    return 0;
                default:
                    Console.Error.WriteLine("""
                        FLIP per macOS

                          flip targets <file>...           formati in cui si possono convertire i file
                          flip convert <FORMATO> <file>... converte, ad esempio: flip convert pdf foto.heic
                          flip engines                     motori disponibili su questo Mac
                          flip install <motore>            installa ffmpeg, pandoc, libreoffice, calibre, tesseract o whisper
                          flip settings                    impostazioni in uso

                          --settings-dir <cartella>        usa impostazioni separate da quelle dell'utente
                        """);
                    return 2;
            }
        }
        catch (Exception ex) when (ex is IOException or ArgumentException or UnauthorizedAccessException or InvalidOperationException or NotSupportedException)
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }

    /// <summary>Stesse garanzie della ruota: file locali, esistenti, niente rete né collegamenti, massimo 128.</summary>
    static string[] Files(string[] arguments)
    {
        string[] full = arguments.Select(Path.GetFullPath).ToArray();
        string[] valid = Policy.ValidateDropPaths(full);
        if (valid.Length == 0)
            throw new ArgumentException(Loc.T(
                "File non validi: servono da 1 a 128 file locali esistenti.",
                "Invalid files: provide 1 to 128 existing local files."));
        return valid;
    }

    static int Targets(string[] files)
    {
        EngineBootstrap.EnsureInitialized();
        var settings = SettingsStore.Current.CreateSnapshot();
        string[] extensions = files.Select(Path.GetExtension).Select(e => e ?? "").ToArray();
        var formats = RoutePlanner.GetReachableTargetFormats(extensions, settings)
            .Select(f => new { extension = f.NormalizedExtension, label = FormatRegistry.GetWheelShortLabel(f.NormalizedExtension), name = f.DisplayName, category = f.Category.ToString() });
        var tools = RoutePlanner.GetAvailableQuickTools(extensions, settings)
            .Select(t => new { id = t.Id, name = t.DisplayName });
        Console.WriteLine(JsonSerializer.Serialize(new { files, formats, tools }, Json));
        return 0;
    }

    static async Task<int> Convert(string format, string[] files)
    {
        EngineBootstrap.EnsureInitialized();
        var settings = SettingsStore.Current.CreateSnapshot();
        using var cancel = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; cancel.Cancel(); };
        var progress = new Progress<double>(fraction => Console.Error.Write($"\r{fraction,4:P0}"));

        var results = await RoutePlanner.ExecuteBatchAsync(files, [format], settings, progress: progress, ct: cancel.Token);
        Console.Error.WriteLine();
        var report = results.Select(r => new
        {
            source = r.SourcePath,
            format = r.TargetExtension,
            success = r.Result.Success,
            outputs = r.Result.OutputFilePaths,
            bytes = r.Result.OutputBytes,
            error = r.Result.Success ? null : r.Result.ErrorMessage,
            // Su una conversione riuscita il motore usa il messaggio per gli avvisi (es. originale non cestinato).
            warning = r.Result.Success ? r.Result.ErrorMessage : null
        }).ToArray();
        Console.WriteLine(JsonSerializer.Serialize(report, Json));
        return report.Length > 0 && report.All(r => r.success) ? 0 : 1;
    }

    static async Task<int> Install(string engineId)
    {
        EngineBootstrap.EnsureInitialized();
        using var cancel = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; cancel.Cancel(); };
        var progress = new Progress<WhisperInstallProgress>(p => Console.Error.WriteLine($"{p.Fraction,4:P0}  {p.Status}"));
        string path = await EngineInstaller.InstallAsync(engineId, progress, cancel.Token);
        Console.WriteLine(JsonSerializer.Serialize(new { engine = engineId, path }, Json));
        return 0;
    }

    static int Engines()
    {
        EngineBootstrap.EnsureInitialized();
        var summary = EngineBootstrap.GetDiagnosticsSummary(SettingsStore.Current.CreateSnapshot());
        Console.WriteLine(JsonSerializer.Serialize(new
        {
            registered = summary.TotalEnginesRegistered,
            available = summary.AvailableEnginesCount,
            edges = summary.TotalAvailableEdges,
            quickTools = summary.RegisteredQuickToolsCount,
            external = summary.ExternalEngineStatuses.ToDictionary(e => e.Key, e => new { available = e.Value.Available, path = e.Value.Path })
        }, Json));
        return 0;
    }
}
