using System.Diagnostics;
using System.IO;
using Flip.Core;
using Flip.Engines;
using Flip.Routing;
using SkiaSharp;
using Xunit;

[assembly: AssemblyFixture(typeof(Flip.Mac.Tests.FlipFixture))]
// Il pianificatore e le impostazioni sono statici: i test girano uno alla volta.
[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace Flip.Mac.Tests;

/// <summary>Impostazioni in una cartella temporanea: i test non toccano quelle dell'utente.</summary>
public sealed class FlipFixture : IDisposable
{
    internal static string Root { get; } = Path.Combine(Path.GetTempPath(), "flip-mac-tests-" + Guid.NewGuid().ToString("N"));

    public FlipFixture()
    {
        Directory.CreateDirectory(Root);
        SettingsStore.UseTestDirectory(Path.Combine(Root, "settings"));
        EngineBootstrap.EnsureInitialized();
    }

    public void Dispose()
    {
        try { Directory.Delete(Root, recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}

internal static class TestFiles
{
    /// <summary>Una cartella vuota per il test, dentro la cartella temporanea della suite.</summary>
    internal static string Workspace(string name)
    {
        string path = Path.Combine(FlipFixture.Root, name + "-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(path);
        return path;
    }

    /// <summary>Immagine con sfumatura, un cerchio pieno e un angolo trasparente.</summary>
    internal static string Png(string folder, string name = "foto.png", int width = 320, int height = 200)
    {
        string path = Path.Combine(folder, name);
        using var bitmap = new SKBitmap(width, height, SKColorType.Rgba8888, SKAlphaType.Premul);
        using (var canvas = new SKCanvas(bitmap))
        {
            using var paint = new SKPaint
            {
                Shader = SKShader.CreateLinearGradient(new SKPoint(0, 0), new SKPoint(width, height),
                    [SKColors.OrangeRed, SKColors.SteelBlue], SKShaderTileMode.Clamp)
            };
            canvas.DrawRect(0, 0, width, height, paint);
            using var dot = new SKPaint { Color = SKColors.Gold, IsAntialias = true };
            canvas.DrawCircle(width / 2f, height / 2f, height / 4f, dot);
            using var clear = new SKPaint { BlendMode = SKBlendMode.Clear };
            canvas.DrawRect(0, 0, 24, 24, clear);
        }
        using var image = SKImage.FromBitmap(bitmap);
        using var data = image.Encode(SKEncodedImageFormat.Png, 100);
        File.WriteAllBytes(path, data.ToArray());
        return path;
    }

    internal static string Text(string folder, string name, string content)
    {
        string path = Path.Combine(folder, name);
        File.WriteAllText(path, content);
        return path;
    }

    /// <summary>Converte con ImageIO di macOS, per creare HEIC, TIFF e simili.</summary>
    internal static string Sips(string source, string format, string destination)
    {
        Run("/usr/bin/sips", "-s", "format", format, source, "--out", destination);
        Assert.True(File.Exists(destination), "sips non ha creato " + destination);
        return destination;
    }

    /// <summary>Larghezza e altezza lette da ImageIO: vale anche per i formati che Skia non legge.</summary>
    internal static (int Width, int Height) Dimensions(string path)
    {
        string output = Run("/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", path);
        int width = 0, height = 0;
        foreach (string line in output.Split('\n'))
        {
            string[] parts = line.Trim().Split(':', 2, StringSplitOptions.TrimEntries);
            if (parts.Length == 2 && parts[0] == "pixelWidth") width = int.Parse(parts[1]);
            if (parts.Length == 2 && parts[0] == "pixelHeight") height = int.Parse(parts[1]);
        }
        return (width, height);
    }

    internal static string Run(string executable, params string[] arguments)
    {
        var info = new ProcessStartInfo(executable) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false };
        foreach (string argument in arguments) info.ArgumentList.Add(argument);
        using var process = Process.Start(info)!;
        string output = process.StandardOutput.ReadToEnd();
        string error = process.StandardError.ReadToEnd();
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, $"{Path.GetFileName(executable)} è uscito con {process.ExitCode}: {error}");
        return output;
    }

    /// <summary>I primi byte del file, per riconoscerne il formato.</summary>
    internal static byte[] Head(string path, int count = 16)
    {
        using var stream = File.OpenRead(path);
        var buffer = new byte[count];
        int read = stream.Read(buffer, 0, count);
        return buffer[..read];
    }
}

internal static class Flip
{
    internal static FlipSettings Settings() => SettingsStore.Current.CreateSnapshot();

    /// <summary>Converte con lo stesso percorso della ruota e restituisce gli output, fallendo con il messaggio del motore.</summary>
    internal static async Task<IReadOnlyList<string>> Convert(string source, string format, FlipSettings? settings = null)
    {
        var results = await RoutePlanner.ExecuteBatchAsync([source], [format], settings ?? Settings(),
            ct: TestContext.Current.CancellationToken);
        var result = Assert.Single(results).Result;
        Assert.True(result.Success, $"{Path.GetFileName(source)} → {format}: {result.ErrorMessage}");
        foreach (string output in result.OutputFilePaths)
            Assert.True(File.Exists(output) && new FileInfo(output).Length > 0, "Output mancante o vuoto: " + output);
        return result.OutputFilePaths;
    }

    internal static string[] Targets(string source) =>
        RoutePlanner.GetReachableTargetFormats(Path.GetExtension(source), Settings())
            .Select(f => f.NormalizedExtension).ToArray();
}
