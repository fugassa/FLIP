using System.Text.RegularExpressions;

namespace Flip.Core;

/// <summary>File di checksum SHA256 pubblicati accanto ai download (aggiornamenti di FLIP e motori esterni).</summary>
internal static class ChecksumFile
{
    /// <summary>Reads the hash for <paramref name="fileName"/> from a "&lt;sha256&gt;  &lt;file&gt;" checksum file.</summary>
    internal static string? Parse(string text, string fileName)
    {
        foreach (string line in text.Split('\n'))
        {
            var match = Regex.Match(line.Trim(), @"^([0-9a-fA-F]{64})\s+\*?(.+)$", RegexOptions.CultureInvariant);
            if (match.Success && string.Equals(match.Groups[2].Value.Trim(), fileName, StringComparison.OrdinalIgnoreCase))
                return match.Groups[1].Value.ToLowerInvariant();
        }
        return null;
    }
}
