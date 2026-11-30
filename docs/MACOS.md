# macOS port

Work in progress on the `feat/macos-core` branch. The conversion engine runs on macOS. The wheel and the Finder integration are not there yet.

## Layout

| Project | Targets | Content |
| --- | --- | --- |
| `src/Flip.Core` | `net10.0`, `net10.0-windows` | The conversion engine: `Core`, `Routing`, `Engines` and the helpers they need. The sources stay in `src/Flip` and are only linked, so upstream changes merge without moved files. |
| `src/Flip` | `net10.0-windows` | The Windows app, unchanged apart from referencing `Flip.Core`. |
| `src/Flip.Mac` | `net10.0` (macOS) | `flip` command line. It goes through the same file checks, route planner and output publishing as the wheel, and prints JSON for the future Mac app. |

WPF code inside the engine is behind `#if WINDOWS`, so the Windows build behaves as before. The generic build is marked for Windows and macOS, so the platform analyzer flags any Windows-only call left unguarded.

## What differs on macOS

- **Images:** SkiaSharp handles PNG, JPEG, WebP and ICO as on Windows. BMP is written in managed code (24-bit, on white, like the WPF path). TIFF and GIF, and decoding of anything Skia cannot read, go through ImageIO with the built-in `/usr/bin/sips`. JPEG XR is Windows-only and is hidden. HEIC/HEIF (iPhone photos) are accepted as inputs.
- **Trash:** originals go to the macOS Trash through `NSFileManager trashItemAtURL:`, the same operation the Finder uses, so Undo can restore them.
- **Settings:** `~/Library/Application Support/FLIP/settings.json`.
- **PDF:** PDFium and SkiaSharp ship native macOS builds; PDF rendering, text extraction and image-to-PDF work.

## Build and try

```bash
dotnet build src/Flip.Mac/Flip.Mac.csproj -c Release
src/Flip.Mac/bin/Release/net10.0/Flip.Mac targets photo.heic
src/Flip.Mac/bin/Release/net10.0/Flip.Mac convert pdf report.xlsx
src/Flip.Mac/bin/Release/net10.0/Flip.Mac engines
```

`--settings-dir <folder>` uses separate settings, which is handy for tests.

The Windows app still builds on a Mac with `-p:EnableWindowsTargeting=true`, which is how changes are checked before CI.

## Not done yet

- External engines: FFmpeg, LibreOffice, Whisper, Tesseract and Calibre are looked up with Windows paths and `.exe` names, and they are downloaded as Windows builds. Pandoc is already found when it is on the `PATH`.
- The Mac app itself: the wheel while dragging from the Finder (this needs Accessibility permission), the menu bar item, Finder Quick Actions, QuickLook previews and the settings window.
- Packaging: a self-contained `.app`, signing and notarization.
