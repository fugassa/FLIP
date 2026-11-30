using System.IO;
using System.Text;
using System.Text.Json;
using SkiaSharp;
using Xunit;

namespace Flip.Mac.Tests;

/// <summary>Conversioni con i motori inclusi: nessun programma esterno richiesto.</summary>
public sealed class ConversionTests
{
    [Theory]
    [InlineData("jpg", new byte[] { 0xFF, 0xD8, 0xFF })]
    [InlineData("webp", new byte[] { (byte)'R', (byte)'I', (byte)'F', (byte)'F' })]
    [InlineData("bmp", new byte[] { (byte)'B', (byte)'M' })]
    [InlineData("gif", new byte[] { (byte)'G', (byte)'I', (byte)'F', (byte)'8' })]
    [InlineData("tiff", new byte[] { (byte)'M', (byte)'M', 0x00, 0x2A })]
    [InlineData("ico", new byte[] { 0x00, 0x00, 0x01, 0x00 })]
    [InlineData("pdf", new byte[] { (byte)'%', (byte)'P', (byte)'D', (byte)'F' })]
    public async Task PngConvertsToEveryImageFormat(string format, byte[] magic)
    {
        string png = TestFiles.Png(TestFiles.Workspace("png-" + format));
        string output = Assert.Single(await Flip.Convert(png, format));

        Assert.Equal("." + format, Path.GetExtension(output));
        Assert.Equal(magic, TestFiles.Head(output, magic.Length));
        if (format is not ("pdf" or "ico"))
            Assert.Equal((320, 200), TestFiles.Dimensions(output));
    }

    [Fact]
    public async Task BmpFlattensTransparencyOnWhite()
    {
        string png = TestFiles.Png(TestFiles.Workspace("bmp-white"));
        string bmp = Assert.Single(await Flip.Convert(png, "bmp"));

        // Il BMP è scritto a mano su macOS: 24 bit, righe dal basso, angolo trasparente diventato bianco.
        byte[] bytes = File.ReadAllBytes(bmp);
        Assert.Equal(24, BitConverter.ToInt16(bytes, 28));
        using var decoded = SKBitmap.Decode(bmp);
        Assert.Equal(SKColors.White, decoded.GetPixel(2, 2));
        Assert.NotEqual(SKColors.White, decoded.GetPixel(160, 100));
    }

    [Fact]
    public async Task TiffIsReadThroughImageIo()
    {
        string folder = TestFiles.Workspace("tiff");
        string tiff = TestFiles.Sips(TestFiles.Png(folder), "tiff", Path.Combine(folder, "scansione.tiff"));

        string png = Assert.Single(await Flip.Convert(tiff, "png"));
        using var decoded = SKBitmap.Decode(png);
        Assert.Equal(320, decoded.Width);
        Assert.Equal(200, decoded.Height);
    }

    [Fact]
    public async Task IphoneHeicPhotosAreAccepted()
    {
        string folder = TestFiles.Workspace("heic");
        string heic = TestFiles.Sips(TestFiles.Png(folder), "heic", Path.Combine(folder, "IMG_0001.heic"));

        string[] targets = Flip.Targets(heic);
        Assert.Contains("jpg", targets);
        Assert.Contains("png", targets);
        Assert.DoesNotContain("heic", targets);

        string jpg = Assert.Single(await Flip.Convert(heic, "jpg"));
        Assert.Equal((320, 200), TestFiles.Dimensions(jpg));
    }

    [Fact]
    public void JpegXrIsHiddenOnMac()
    {
        string png = TestFiles.Png(TestFiles.Workspace("jxr"));
        string[] targets = Flip.Targets(png);
        Assert.DoesNotContain("wdp", targets);
        Assert.DoesNotContain("jxr", targets);
    }

    [Fact]
    public async Task DataKeepsAccentsAcrossFormats()
    {
        string folder = TestFiles.Workspace("data");
        string json = TestFiles.Text(folder, "città.json", """{"items":[{"id":1,"città":"Napoli"},{"id":2,"città":"Torino"}]}""");

        string yaml = Assert.Single(await Flip.Convert(json, "yaml"));
        Assert.Contains("città", File.ReadAllText(yaml, Encoding.UTF8));
        Assert.Contains("Napoli", File.ReadAllText(yaml, Encoding.UTF8));

        string xml = Assert.Single(await Flip.Convert(json, "xml"));
        Assert.Contains("Torino", File.ReadAllText(xml, Encoding.UTF8));
    }

    [Fact]
    public async Task SemicolonCsvBecomesJsonAndSpreadsheet()
    {
        string folder = TestFiles.Workspace("csv");
        string csv = TestFiles.Text(folder, "vendite.csv", "nome;quantità;prezzo\nCaffè;2;1,20\nCornetto;3;1,50\n");

        string json = Assert.Single(await Flip.Convert(csv, "json"));
        using var document = JsonDocument.Parse(File.ReadAllText(json));
        Assert.Equal(2, document.RootElement.GetArrayLength());
        Assert.Equal("Caffè", document.RootElement[0].GetProperty("nome").GetString());

        string xlsx = Assert.Single(await Flip.Convert(csv, "xlsx"));
        Assert.Equal("PK"u8.ToArray(), TestFiles.Head(xlsx, 2));

        string pdf = Assert.Single(await Flip.Convert(xlsx, "pdf"));
        Assert.Equal("%PDF"u8.ToArray(), TestFiles.Head(pdf, 4));
    }

    [Fact]
    public async Task PdfRendersWithNativePdfium()
    {
        string folder = TestFiles.Workspace("pdf");
        string md = TestFiles.Text(folder, "nota.txt", "Prova FLIP su Mac\n\nTesto con accenti: perché, città.\n");
        string pdf = Assert.Single(await Flip.Convert(md, "pdf"));

        string png = Assert.Single(await Flip.Convert(pdf, "png"));
        using var page = SKBitmap.Decode(png);
        Assert.True(page.Width > 500 && page.Height > page.Width, $"Pagina inattesa: {page.Width}x{page.Height}");

        string txt = Assert.Single(await Flip.Convert(pdf, "txt"));
        Assert.Contains("città", File.ReadAllText(txt, Encoding.UTF8));
    }

    [Theory]
    [InlineData("stl")]
    [InlineData("glb")]
    [InlineData("ply")]
    public async Task ObjModelConverts(string format)
    {
        string folder = TestFiles.Workspace("obj-" + format);
        string obj = TestFiles.Text(folder, "cubo.obj", """
            v 0 0 0
            v 1 0 0
            v 1 1 0
            v 0 1 0
            v 0 0 1
            v 1 0 1
            v 1 1 1
            v 0 1 1
            f 1 2 3 4
            f 5 8 7 6
            f 1 5 6 2
            f 2 6 7 3
            f 3 7 8 4
            f 5 1 4 8
            """);

        string output = Assert.Single(await Flip.Convert(obj, format));
        Assert.True(new FileInfo(output).Length > 80);
    }

    [Fact]
    public async Task ExistingOutputGetsANewName()
    {
        string folder = TestFiles.Workspace("conflict");
        string png = TestFiles.Png(folder);
        File.WriteAllText(Path.Combine(folder, "foto.jpg"), "file dell'utente");

        string jpg = Assert.Single(await Flip.Convert(png, "jpg"));
        Assert.NotEqual(Path.Combine(folder, "foto.jpg"), jpg);
        Assert.Equal("file dell'utente", File.ReadAllText(Path.Combine(folder, "foto.jpg")));
    }
}
