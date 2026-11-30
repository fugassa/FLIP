using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace Flip.Core;

/// <summary>
/// Cestino di macOS tramite <c>-[NSFileManager trashItemAtURL:resultingItemURL:error:]</c>, la stessa operazione
/// del Finder: il file resta recuperabile con "Rimetti al suo posto" e FLIP conosce il percorso per l'Annulla.
/// </summary>
[SupportedOSPlatform("macos")]
internal static class MacTrash
{
    const string ObjC = "/usr/lib/libobjc.A.dylib";
    const string Foundation = "/System/Library/Frameworks/Foundation.framework/Foundation";
    static readonly Lazy<bool> FoundationLoaded = new(() => NativeLibrary.TryLoad(Foundation, out _));

    /// <summary>Sposta <paramref name="path"/> nel Cestino e restituisce dove è finito, o null se macOS non lo dice.</summary>
    internal static string? MoveToTrash(string path)
    {
        if (!FoundationLoaded.Value) throw new IOException("Foundation non disponibile: il Cestino richiede macOS.");
        nint pool = objc_autoreleasePoolPush();
        try
        {
            nint text = SendString(objc_getClass("NSString"), Selector("stringWithUTF8String:"), path);
            nint url = Send(objc_getClass("NSURL"), Selector("fileURLWithPath:"), text);
            nint manager = Send(objc_getClass("NSFileManager"), Selector("defaultManager"));
            if (text == 0 || url == 0 || manager == 0) throw new IOException("Il Cestino di macOS non è raggiungibile.");

            if (!SendTrash(manager, Selector("trashItemAtURL:resultingItemURL:error:"), url, out nint resulting, out nint error))
            {
                string reason = error != 0 ? Utf8(Send(error, Selector("localizedDescription"))) ?? "" : "";
                throw new IOException($"macOS non ha spostato il file nel Cestino: {Path.GetFileName(path)} {reason}".TrimEnd());
            }
            return resulting != 0 ? Utf8(Send(resulting, Selector("path"))) : null;
        }
        finally { objc_autoreleasePoolPop(pool); }
    }

    static nint Selector(string name) => sel_registerName(name);

    static string? Utf8(nint nsString) =>
        nsString == 0 ? null : Marshal.PtrToStringUTF8(Send(nsString, Selector("UTF8String")));

    [DllImport(ObjC)] static extern nint objc_getClass([MarshalAs(UnmanagedType.LPUTF8Str)] string name);
    [DllImport(ObjC)] static extern nint sel_registerName([MarshalAs(UnmanagedType.LPUTF8Str)] string name);
    [DllImport(ObjC)] static extern nint objc_autoreleasePoolPush();
    [DllImport(ObjC)] static extern void objc_autoreleasePoolPop(nint pool);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")] static extern nint Send(nint receiver, nint selector);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")] static extern nint Send(nint receiver, nint selector, nint argument);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")]
    static extern nint SendString(nint receiver, nint selector, [MarshalAs(UnmanagedType.LPUTF8Str)] string argument);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")]
    [return: MarshalAs(UnmanagedType.I1)]
    static extern bool SendTrash(nint receiver, nint selector, nint url, out nint resultingUrl, out nint error);
}
