using System.Diagnostics;
using System.IO;
using System.Text;
using Flip.Core;

namespace Flip.Engines;

/// <summary>
/// Motori esterni su macOS. Si cercano dove li mettono Homebrew, MacPorts e le app in /Applications,
/// perché un'app avviata dal Finder non eredita il PATH del Terminale. Si installano con Homebrew:
/// pacchetti firmati e aggiornabili, invece di binari scaricati a mano che Gatekeeper bloccherebbe.
/// </summary>
internal static class MacEngines
{
    static readonly string[] PackageManagerBins = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"];
    static readonly string[] HomebrewExecutables = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"];

    /// <summary>Cartelle in cui cercare il motore, in ordine di preferenza.</summary>
    internal static IEnumerable<string> SearchFolders(string engineId)
    {
        string? bundle = engineId switch
        {
            "libreoffice" => "LibreOffice.app",
            "calibre" => "calibre.app",
            _ => null
        };
        if (bundle != null)
        {
            yield return Path.Combine("/Applications", bundle, "Contents", "MacOS");
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (!string.IsNullOrWhiteSpace(home))
                yield return Path.Combine(home, "Applications", bundle, "Contents", "MacOS");
        }
        foreach (string bin in PackageManagerBins) yield return bin;
    }

    /// <summary>Homebrew, se installato.</summary>
    internal static string? Homebrew => HomebrewExecutables.FirstOrDefault(File.Exists);

    /// <summary>Pacchetto Homebrew del motore: formula o cask (app grafica).</summary>
    internal static (string Name, bool Cask)? HomebrewPackage(string engineId) => engineId switch
    {
        "ffmpeg" => ("ffmpeg", false),
        "pandoc" => ("pandoc", false),
        "tesseract" => ("tesseract", false),
        "whisper" => ("whisper-cpp", false),
        "libreoffice" => ("libreoffice", true),
        "calibre" => ("calibre", true),
        _ => null
    };

    /// <summary>Comando da mostrare a chi installa a mano, ad esempio "brew install --cask libreoffice".</summary>
    internal static string? InstallCommand(string engineId) =>
        HomebrewPackage(engineId) is { } package ? "brew install " + (package.Cask ? "--cask " : "") + package.Name : null;

    /// <summary>
    /// Installa il motore con Homebrew e ne salva il percorso. Riporta l'avanzamento tra
    /// <paramref name="from"/> e <paramref name="to"/>, così l'installer di Whisper può aggiungere il modello dopo.
    /// </summary>
    internal static async Task<string> InstallViaHomebrewAsync(
        string engineId, IProgress<WhisperInstallProgress>? progress, CancellationToken cancellationToken,
        double from = 0.02, double to = 1.0)
    {
        var package = HomebrewPackage(engineId) ?? throw new NotSupportedException(Loc.F(
            "Nessun pacchetto Homebrew per {0}.", "No Homebrew package for {0}.", engineId));
        string brew = Homebrew ?? throw new IOException(Loc.F(
            "Serve Homebrew (https://brew.sh) per installare {0}. Poi esegui: {1}",
            "Homebrew (https://brew.sh) is needed to install {0}. Then run: {1}",
            engineId, InstallCommand(engineId)));

        progress?.Report(new(from, Loc.F("Installazione di {0} con Homebrew…", "Installing {0} with Homebrew…", package.Name)));
        var info = new ProcessStartInfo(brew)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        info.ArgumentList.Add("install");
        if (package.Cask) info.ArgumentList.Add("--cask");
        info.ArgumentList.Add(package.Name);
        // Nessuna domanda nel Terminale: FLIP non ha una console dove rispondere.
        info.Environment["NONINTERACTIVE"] = "1";
        info.Environment["HOMEBREW_NO_ENV_HINTS"] = "1";
        info.Environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1";

        var tail = new StringBuilder();
        int lines = 0;
        void Collect(string? line)
        {
            if (string.IsNullOrWhiteSpace(line)) return;
            lock (tail)
            {
                tail.AppendLine(line);
                if (tail.Length > 4000) tail.Remove(0, tail.Length - 4000);
                lines++;
            }
            // Homebrew non dà percentuali: avanza piano a ogni riga senza arrivare alla fine.
            double fraction = from + (to - from) * 0.9 * (1 - Math.Exp(-lines / 25.0));
            progress?.Report(new(fraction, line.Trim().Length > 90 ? line.Trim()[..90] + "…" : line.Trim()));
        }

        using var process = Process.Start(info) ?? throw new IOException(Loc.T("Impossibile avviare Homebrew.", "Unable to start Homebrew."));
        process.OutputDataReceived += (_, e) => Collect(e.Data);
        process.ErrorDataReceived += (_, e) => Collect(e.Data);
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
        try
        {
            await process.WaitForExitAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
            throw;
        }

        CliResolver.VerifyAndDetectEngines(SettingsStore.Current);
        string? resolved = CliResolver.Resolve(engineId);
        if (resolved == null)
        {
            string log;
            lock (tail) log = tail.ToString().Trim();
            throw new IOException(process.ExitCode != 0
                ? Loc.F("Homebrew ha restituito il codice {0} per {1}: {2}", "Homebrew returned code {0} for {1}: {2}", process.ExitCode, package.Name, log)
                : Loc.F("{0} installato, ma FLIP non trova ancora l'eseguibile.", "{0} installed, but FLIP cannot find the executable yet.", package.Name));
        }

        // Whisper salva da sé il percorso, dopo aver aggiunto il modello.
        if (engineId != "whisper")
            SettingsStore.Current.Update(s => s.CustomEnginePaths[engineId] = resolved);
        progress?.Report(new(to, engineId == "whisper" ? package.Name : Loc.T("● PRONTO", "● READY")));
        return resolved;
    }

    /// <summary>
    /// Decodifica l'audio in WAV mono 16 kHz con afconvert, incluso in macOS (MP3, M4A, AAC, AIFF, FLAC, CAF):
    /// Whisper funziona anche senza FFmpeg, come su Windows con Media Foundation.
    /// </summary>
    internal static async Task DecodeToWav16kMonoAsync(string sourcePath, string wavPath, CancellationToken cancellationToken)
    {
        const string afconvert = "/usr/bin/afconvert";
        if (!File.Exists(afconvert))
            throw new IOException(Loc.T("Per leggere questo audio serve FFmpeg.", "FFmpeg is needed to read this audio."));
        var (exitCode, _, stderr) = await CliResolver.RunProcessAsync(afconvert,
            ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", sourcePath, wavPath],
            Path.GetDirectoryName(wavPath), cancellationToken, timeoutSeconds: 600).ConfigureAwait(false);
        if (exitCode != 0 || !File.Exists(wavPath) || new FileInfo(wavPath).Length <= 44)
            throw new IOException(Loc.F("Decodifica audio non riuscita: {0}", "Audio decoding failed: {0}", stderr.Trim()));
    }
}
