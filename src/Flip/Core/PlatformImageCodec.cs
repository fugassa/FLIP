using System.Diagnostics;
using System.IO;
using SkiaSharp;
#if WINDOWS
using System.Windows.Media.Imaging;
#endif

namespace Flip.Core;

/// <summary>
/// Formati che SkiaSharp non sa leggere (TIFF, JPEG XR, HEIC) o scrivere (BMP, GIF, TIFF, JPEG XR).
/// Su Windows usa i codec WPF, come prima. Su macOS scrive i BMP da sé e affida il resto a ImageIO
/// tramite <c>sips</c>, incluso nel sistema: niente librerie native in più da distribuire.
/// </summary>
internal static class PlatformImageCodec
{
    const string Sips = "/usr/bin/sips";
    static readonly TimeSpan SipsTimeout = TimeSpan.FromSeconds(90);

    /// <summary>Formati di uscita (maiuscoli, come in <see cref="Flip.ConversionEngine.WriteImage"/>) scrivibili qui.</summary>
    internal static bool CanEncode(string format) => format.ToUpperInvariant() switch
    {
        "BMP" => true,
        "GIF" or "TIFF" => OperatingSystem.IsWindows() || OperatingSystem.IsMacOS(),
        "WDP" or "JXR" => OperatingSystem.IsWindows(),
        _ => false
    };

    /// <summary>Decodifica un'immagine che SkiaSharp non riconosce, con lo stesso limite di pixel del chiamante.</summary>
    internal static SKBitmap DecodeFallback(byte[] bytes, long maxPixels, string tooLargeMessage)
    {
#if WINDOWS
        using var memory = new MemoryStream(bytes);
        var decoder = BitmapDecoder.Create(memory, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnDemand);
        var frame = decoder.Frames[0];
        if ((long)frame.PixelWidth * frame.PixelHeight > maxPixels) throw new IOException(tooLargeMessage);
        return ImagePixels.FromWpf(frame);
#else
        if (!OperatingSystem.IsMacOS())
            throw new IOException("Formato immagine non supportato su questo sistema.");
        string work = CreateWorkDirectory();
        try
        {
            string input = Path.Combine(work, "input");
            File.WriteAllBytes(input, bytes);
            // Le dimensioni si leggono dall'intestazione prima di decodificare: un'immagine enorme non entra in memoria.
            var (width, height) = ReadDimensions(input);
            if (width <= 0 || height <= 0) throw new IOException("Immagine corrotta o non decodificabile.");
            if (width * height > maxPixels) throw new IOException(tooLargeMessage);
            string png = Path.Combine(work, "decoded.png");
            RunSips(["-s", "format", "png", input, "--out", png]);
            using var data = SKData.Create(png) ?? throw new IOException("Immagine corrotta o non decodificabile.");
            using var codec = SKCodec.Create(data) ?? throw new IOException("Immagine corrotta o non decodificabile.");
            if ((long)codec.Info.Width * codec.Info.Height > maxPixels) throw new IOException(tooLargeMessage);
            var result = ImagePixels.Decode(codec, out SKBitmap bitmap);
            if (result != SKCodecResult.Success)
            {
                bitmap.Dispose();
                throw new IOException("Immagine corrotta o incompleta: " + result);
            }
            return bitmap;
        }
        finally { DeleteQuietly(work); }
#endif
    }

    /// <summary>
    /// Scrive <paramref name="bitmap"/> in BMP, GIF, TIFF o JPEG XR. <paramref name="mode"/> è
    /// <see cref="FileMode.Create"/> (sovrascrive) o <see cref="FileMode.CreateNew"/> (fallisce se esiste).
    /// </summary>
    internal static void Encode(SKBitmap bitmap, string path, string format, FileMode mode)
    {
        string upper = format.ToUpperInvariant();
#if WINDOWS
        BitmapEncoder encoder = upper switch
        {
            "BMP" => new BmpBitmapEncoder(),
            "GIF" => new GifBitmapEncoder(),
            "TIFF" or "TIF" => new TiffBitmapEncoder(),
            "WDP" or "JXR" => new WmpBitmapEncoder(),
            _ => throw new IOException("Encoder non supportato: " + format)
        };
        ImagePixels.SaveWithWpf(bitmap, path, encoder, mode);
#else
        if (upper == "BMP")
        {
            WriteBmp(bitmap, path, mode);
            return;
        }
        if (upper is not ("GIF" or "TIFF" or "TIF") || !OperatingSystem.IsMacOS())
            throw new IOException("Encoder non supportato: " + format);
        if (mode == FileMode.CreateNew && File.Exists(path))
            throw new IOException("Il file esiste già: " + path);

        string work = CreateWorkDirectory();
        try
        {
            string png = Path.Combine(work, "source.png");
            using (var image = SKImage.FromBitmap(bitmap))
            using (var encoded = image.Encode(SKEncodedImageFormat.Png, 100) ?? throw new IOException("Encoder immagine non disponibile."))
            using (var stream = new FileStream(png, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                encoded.SaveTo(stream);
            string staged = Path.Combine(work, upper == "GIF" ? "output.gif" : "output.tiff");
            RunSips(["-s", "format", upper == "GIF" ? "gif" : "tiff", png, "--out", staged]);
            if (!File.Exists(staged) || new FileInfo(staged).Length == 0)
                throw new IOException("Encoder immagine non disponibile: " + format);
            File.Move(staged, path, overwrite: mode != FileMode.CreateNew);
        }
        finally { DeleteQuietly(work); }
#endif
    }

    /// <summary>
    /// BMP a 24 bit su sfondo bianco, come la versione Windows: i visualizzatori ignorano l'alfa dei BMP
    /// e le parti trasparenti diventerebbero nere.
    /// </summary>
    internal static void WriteBmp(SKBitmap bitmap, string path, FileMode mode)
    {
        using var flattened = ImagePixels.FlattenOnWhite(bitmap);
        int width = flattened.Width, height = flattened.Height;
        int rowBytes = (width * 3 + 3) & ~3;
        long imageBytes = (long)rowBytes * height;
        if (imageBytes > int.MaxValue - 54) throw new IOException("Immagine troppo grande per il formato BMP.");

        using var file = new FileStream(path, mode, FileAccess.Write, FileShare.None);
        using var writer = new BinaryWriter(file);
        // BITMAPFILEHEADER
        writer.Write((byte)'B'); writer.Write((byte)'M');
        writer.Write((int)(54 + imageBytes));
        writer.Write(0);
        writer.Write(54);
        // BITMAPINFOHEADER, righe dal basso verso l'alto
        writer.Write(40);
        writer.Write(width);
        writer.Write(height);
        writer.Write((short)1);
        writer.Write((short)24);
        writer.Write(0);
        writer.Write((int)imageBytes);
        writer.Write(3780); writer.Write(3780); // 96 DPI
        writer.Write(0); writer.Write(0);

        var row = new byte[rowBytes];
        for (int y = height - 1; y >= 0; y--)
        {
            for (int x = 0; x < width; x++)
            {
                SKColor c = flattened.GetPixel(x, y);
                row[x * 3] = c.Blue; row[x * 3 + 1] = c.Green; row[x * 3 + 2] = c.Red;
            }
            writer.Write(row);
        }
        writer.Flush();
        file.Flush(true);
    }

    static (long Width, long Height) ReadDimensions(string path)
    {
        string output = RunSips(["-g", "pixelWidth", "-g", "pixelHeight", path]);
        long width = 0, height = 0;
        foreach (string line in output.Split('\n'))
        {
            string[] parts = line.Trim().Split(':', 2, StringSplitOptions.TrimEntries);
            if (parts.Length != 2 || !long.TryParse(parts[1], out long value)) continue;
            if (parts[0] == "pixelWidth") width = value;
            else if (parts[0] == "pixelHeight") height = value;
        }
        return (width, height);
    }

    static string RunSips(IReadOnlyList<string> arguments)
    {
        if (!File.Exists(Sips)) throw new IOException("sips non trovato: serve macOS.");
        var info = new ProcessStartInfo(Sips)
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        foreach (string argument in arguments) info.ArgumentList.Add(argument);
        using var process = Process.Start(info) ?? throw new IOException("Impossibile avviare sips.");
        var stdout = process.StandardOutput.ReadToEndAsync();
        var stderr = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(SipsTimeout))
        {
            try { process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
            throw new IOException("Conversione immagine scaduta.");
        }
        if (process.ExitCode != 0)
            throw new IOException("Immagine corrotta o non decodificabile: " + stderr.Result.Trim());
        return stdout.Result;
    }

    static string CreateWorkDirectory()
    {
        string work = Path.Combine(Path.GetTempPath(), "flip-image-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(work);
        return work;
    }

    static void DeleteQuietly(string directory)
    {
        try { Directory.Delete(directory, recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
