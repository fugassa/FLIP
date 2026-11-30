using System.IO;
using Flip.Core;
using Flip.Engines;
using Xunit;

namespace Flip.Mac.Tests;

/// <summary>Le parti scritte apposta per macOS: Cestino, impostazioni, motori esterni, audio di sistema.</summary>
public sealed class MacIntegrationTests
{
    [Fact]
    public async Task ReplacedOriginalGoesToTrashAndUndoBringsItBack()
    {
        string folder = TestFiles.Workspace("trash");
        string png = TestFiles.Png(folder, "flip-test-cestino.png", 32, 32);
        var settings = new FlipSettings { ReplaceOriginalToRecycleBin = true };

        string jpg = Assert.Single(await Flip.Convert(png, "jpg", settings));
        Assert.False(File.Exists(png), "L'originale doveva finire nel Cestino.");

        // L'Annulla di FLIP ripesca l'originale dal Cestino di macOS.
        var (restored, missing) = OutputPathAllocator.RestoreOriginals([jpg]);
        Assert.Equal(1, restored);
        Assert.Empty(missing);
        Assert.True(File.Exists(png));
    }

    [Fact]
    public void TrashReportsWhereTheFileWent()
    {
        string file = Path.Combine(TestFiles.Workspace("trash-direct"), "flip-test-diretto.txt");
        File.WriteAllText(file, "prova");

        string? trashed = MacTrash.MoveToTrash(file);
        try
        {
            Assert.False(File.Exists(file));
            Assert.NotNull(trashed);
            Assert.True(File.Exists(trashed), "Il file deve essere nel Cestino: " + trashed);
        }
        finally
        {
            // Non lasciare file di prova nel Cestino dell'utente.
            if (trashed != null && File.Exists(trashed)) File.Delete(trashed);
        }
    }

    [Fact]
    public void SettingsLiveInApplicationSupport()
    {
        // Il percorso reale, non quello dei test: ~/Library/Application Support/FLIP/settings.json.
        string expected = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            "Library", "Application Support", "FLIP", "settings.json");
        Assert.Equal(expected, SettingsStore.SettingsFilePath);
    }

    [Fact]
    public void EnginesAreSearchedWhereMacInstallsThem()
    {
        string[] office = MacEngines.SearchFolders("libreoffice").ToArray();
        Assert.Equal("/Applications/LibreOffice.app/Contents/MacOS", office[0]);
        Assert.Contains("/opt/homebrew/bin", office);
        Assert.Contains("/usr/local/bin", office);

        Assert.Contains("/Applications/calibre.app/Contents/MacOS", MacEngines.SearchFolders("calibre"));
        Assert.Equal("brew install --cask libreoffice", MacEngines.InstallCommand("libreoffice"));
        Assert.Equal("brew install whisper-cpp", MacEngines.InstallCommand("whisper"));
        Assert.Equal("brew install ffmpeg", MacEngines.InstallCommand("ffmpeg"));
    }

    [Fact]
    public void HomebrewWhisperIsRecognised()
    {
        string folder = TestFiles.Workspace("whisper");
        string cli = Path.Combine(folder, "whisper-cli");
        File.WriteAllText(cli, "#!/bin/sh\n");
        File.SetUnixFileMode(cli, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);

        Assert.True(LocalAiEngine.IsWhisperCpp(cli));
        string? found = WhisperLocator.FindBestExecutable([folder]);
        Assert.NotNull(found);
        Assert.Equal("whisper-cli", Path.GetFileName(found));
    }

    [Fact]
    public void InstalledEnginesAreFound()
    {
        // Ogni motore presente su questo Mac (Homebrew, MacPorts, /Applications) deve essere trovato.
        foreach (string id in new[] { "ffmpeg", "pandoc", "tesseract", "libreoffice", "calibre" })
        {
            string? expected = MacEngines.SearchFolders(id)
                .SelectMany(folder => new[] { "ffmpeg", "pandoc", "tesseract", "soffice", "ebook-convert" }.Select(name => Path.Combine(folder, name)))
                .FirstOrDefault(path => File.Exists(path) && Path.GetFileName(path) == ExecutableFor(id));
            if (expected == null) continue;
            Assert.NotNull(CliResolver.Resolve(id, new FlipSettings()));
        }

        static string ExecutableFor(string id) => id switch
        {
            "libreoffice" => "soffice",
            "calibre" => "ebook-convert",
            _ => id
        };
    }

    [Fact]
    public async Task AudioIsDecodedWithoutFfmpeg()
    {
        // Whisper vuole WAV mono a 16 kHz: su macOS lo prepara afconvert, incluso nel sistema.
        string folder = TestFiles.Workspace("audio");
        string wav = Path.Combine(folder, "tono.wav");
        WriteTone(wav, 44100, seconds: 1);
        string m4a = Path.Combine(folder, "tono.m4a");
        TestFiles.Run("/usr/bin/afconvert", "-f", "m4af", "-d", "aac", wav, m4a);

        string decoded = Path.Combine(folder, "decodificato.wav");
        await MacEngines.DecodeToWav16kMonoAsync(m4a, decoded, TestContext.Current.CancellationToken);

        byte[] header = File.ReadAllBytes(decoded)[..44];
        Assert.Equal("RIFF"u8.ToArray(), header[..4]);
        Assert.Equal(1, BitConverter.ToInt16(header, 22));      // mono
        Assert.Equal(16000, BitConverter.ToInt32(header, 24));  // 16 kHz
        Assert.Equal(16, BitConverter.ToInt16(header, 34));     // 16 bit
    }

    [Fact]
    public async Task FfmpegConvertsAudioWhenInstalled()
    {
        Assert.SkipWhen(CliResolver.Resolve("ffmpeg", new FlipSettings()) is null, "FFmpeg non è installato su questo Mac.");
        string folder = TestFiles.Workspace("ffmpeg");
        string wav = Path.Combine(folder, "tono.wav");
        WriteTone(wav, 44100, seconds: 2);

        string mp3 = Assert.Single(await Flip.Convert(wav, "mp3"));
        byte[] head = TestFiles.Head(mp3, 3);
        Assert.True(head.AsSpan().StartsWith("ID3"u8) || (head[0] == 0xFF && (head[1] & 0xE0) == 0xE0), "Non sembra un MP3.");
    }

    [Fact]
    public async Task PandocConvertsMarkdownWhenInstalled()
    {
        Assert.SkipWhen(CliResolver.Resolve("pandoc", new FlipSettings()) is null, "Pandoc non è installato su questo Mac.");
        string md = TestFiles.Text(TestFiles.Workspace("pandoc"), "nota.md", "# Titolo\n\nTesto con **grassetto** e città.\n");

        string docx = Assert.Single(await Flip.Convert(md, "docx"));
        Assert.Equal("PK"u8.ToArray(), TestFiles.Head(docx, 2));
        using var archive = System.IO.Compression.ZipFile.OpenRead(docx);
        using var reader = new StreamReader(archive.GetEntry("word/document.xml")!.Open());
        string body = reader.ReadToEnd();
        Assert.Contains("grassetto", body);
        Assert.Contains("città", body);
    }

    [Fact]
    public async Task LibreOfficeConvertsWordToPdfWhenInstalled()
    {
        Assert.SkipWhen(CliResolver.Resolve("libreoffice", new FlipSettings()) is null, "LibreOffice non è installato su questo Mac.");
        string folder = TestFiles.Workspace("office");
        string csv = TestFiles.Text(folder, "tabella.csv", "a,b\n1,2\n");
        string odt = Assert.Single(await Flip.Convert(csv, "ods"));
        string pdf = Assert.Single(await Flip.Convert(odt, "pdf"));
        Assert.Equal("%PDF"u8.ToArray(), TestFiles.Head(pdf, 4));
    }

    static void WriteTone(string path, int rate, int seconds)
    {
        int samples = rate * seconds;
        using var writer = new BinaryWriter(File.Create(path));
        writer.Write("RIFF"u8); writer.Write(36 + samples * 2); writer.Write("WAVE"u8);
        writer.Write("fmt "u8); writer.Write(16); writer.Write((short)1); writer.Write((short)1);
        writer.Write(rate); writer.Write(rate * 2); writer.Write((short)2); writer.Write((short)16);
        writer.Write("data"u8); writer.Write(samples * 2);
        for (int i = 0; i < samples; i++)
            writer.Write((short)(Math.Sin(2 * Math.PI * 440 * i / rate) * 12000));
    }
}
