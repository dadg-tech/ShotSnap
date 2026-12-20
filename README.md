# ShotSnap

**Press `⌘⇧2`. Drag. Done — a studio-grade screenshot is ready to paste.**

> **`1.8 MB`** `.app` · **`13 MB`** idle footprint · **`~27–40 ms`** style + PNG encode · **`0`** third-party deps

Pure **Swift 6 + AppKit** (`ScreenCaptureKit`, `CoreGraphics`, `ImageIO`, `Vision`). Leaves macOS's native `⌘⇧4` untouched.

![ShotSnap Demo](assets/demo.gif)

---

## Install

Requires **macOS 14.0+** (Apple Silicon).

### Homebrew (recommended)

```bash
brew install --cask dadg-tech/tap/shotsnap
xattr -cr /Applications/ShotSnap.app   # release builds are ad-hoc signed (unnotarized)
open /Applications/ShotSnap.app
```

### Build from source (requires Swift 6 / Xcode CLT)

```bash
git clone https://github.com/dadg-tech/ShotSnap.git
cd ShotSnap
./build.sh
ditto ShotSnap.app /Applications/ShotSnap.app
open /Applications/ShotSnap.app
```

- Grant **Screen Recording** and **Accessibility** from the `camera.viewfinder` menu-bar icon.
- `build.sh` auto-signs with your **Apple Development** cert (fallback ad-hoc) so permissions survive rebuilds.
- Enable **Launch at Login** from the menu bar, or via LaunchAgent:

```bash
cat <<'EOF' > ~/Library/LaunchAgents/local.shotsnap.app.plist
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.shotsnap.app</string>
  <key>ProgramArguments</key><array><string>/Applications/ShotSnap.app/Contents/MacOS/ShotSnap</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/local.shotsnap.app.plist
```

---

## Usage

| Action | Result |
| --- | --- |
| **`⌘⇧2`** *(default)* | Styled capture (`⌥⇧4`, `⌃⇧4`, `⌘⇧4` override, or Off in menu) |
| **`⌘⌥⇧2`** | Capture Element • hover and click a highlighted item |
| **Scroll or `↑` / `↓` in Element** | Expand to a parent or return to the child under the pointer |
| **`Space` in Element** | Switch to manual region selection |
| **`Space` / `Esc`** | Toggle region ↔ window snap / Cancel |
| **Click / drag thumbnail** | Open in **Preview.app** / Drag PNG directly into chat |
| **Hover pill** | Pause 5 s auto-dismiss; switch 8 themes or **Clean / Raw** live |
| **`OCR` / `Pin` / `Edit` / `Finder`** | Copy EN/RU text / Float on top / Pixelate & arrows / Reveal file |

**Capture Element** also runs from the menu bar. Grant Accessibility and Screen Recording.
ShotSnap uses the app's accessibility tree, so available blocks vary by site and browser.
Only the highlighted rectangle on the current display is captured, including any overlapping windows.
Smart selects the nearest suitable article or a high-confidence card. Otherwise it starts at the item under the pointer.
Scroll or use the arrow keys to change levels while the page stays in place. Nearly identical frames
and oversized wrappers that extend far outside their parent are skipped.
If no element or only the full area is available, press Space to drag a region or right-click to cancel.
Element captures skip automatic margin trimming and post cleanup. Click Raw in the preview to apply
cleanup to that shot, or OCR to copy text. Your usual save and auto-paste settings still apply.

**Record a clip:** Press `⌘⇧2`, tap `G`, and select the area. Press `Space` to stop or `Esc` to cancel. The clip preview shows its dimensions and file size. Use **Trim** to set the start and end, pick a theme, or export to the other format without re-recording. Each export is a new file and is copied to the clipboard.

**Wallpaper** uses the desktop image of the captured display. For macOS Aerials, ShotSnap reads the local wallpaper selection and uses a still frame matching the display orientation and light or dark appearance. **Wallpaper (Blurred)** softens only the background. Both fall back to Graphite if macOS provides no readable image. The URL theme values are `wallpaper` and `wallpaper-blur`.

**Automation:** `open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1"`

---

## Pipeline

```text
⌘⇧2 (CGEventTap) → Non-activating NSPanel overlay (hint + flash + Screen Capture.aif)
  → One-shot ScreenCaptureKit (excludes own PID, no background stream)
  → Smart Post Cleaner (outer margins, sidebars, top banners, Likes/RT rows)
  → CoreGraphics + ImageIO (rounded corners, shadow, framing, Core Image for wallpaper blur)
  → NSPasteboard + optional atomic save (com.apple.screencapture folder)
  → Interactive preview pill (released completely on dismiss)
```

---

## Open-Source Comparison

| Capability | **ShotSnap** | **Flameshot** | **Ksnip** | **ShareX** | **Ray.so / Carbon** | **Kap** | **CLI Scripts** |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Native macOS (Swift/AppKit) | **Yes** | Qt | Qt | Win only | Web | Electron | CLI |
| Zero third-party deps | **Yes** | No | No | No | No | No | No |
| Auto-beautify + framing | **Yes** | No | No | Basic | **Yes** | No | Script |
| Smart post UI cleaner (Vision) | **Yes** | No | No | No | No | No | No |
| Instant paste / app routing | **Yes** | Clipboard | Clipboard | Win | Manual | No | Script |
| OCR / Pin / Quick Edit | **Yes** | Pin / Edit | Pin / Edit | Win | No | No | No |
| URL scheme (`shotsnap://`) | **Yes** | CLI | CLI | CLI | No | Plugins | CLI |

*Feature comparison from documented architectures; no competitor binaries were benchmarked locally.*

---

## Benchmarks (Apple M4 Pro, macOS 27.3, Swift 6.4.4 `-O`)

| Metric | Value |
| --- | ---: |
| Signed `.app` bundle (incl. Retina icon) / Core binary | **1.8 MB** / **300 KB** |
| Idle physical footprint (`footprint`) / RSS (`ps`) | **13 MB** / **38.8 MB** |
| External dylibs (`otool -L`) | **0** |
| `1600×1000 → 1792×1192` Clean (p50 / p95) | **23.0 / 23.4 ms** (`53.9 KB`) |
| `1600×1000 → 1792×1192` Ocean (p50 / p95) | **38.2 / 39.1 ms** (`528.2 KB`) |
| `NSImage + NSBitmapImageRep` Ocean (p50 / p95) | 41.1 / 41.6 ms (**1.07× slower**) |
| `2880×1800 → 3072×1992` Ocean p95 tail | **107.1 ms** vs `124.7 ms` (**−14%**) |
| Avoided `CIContext` cold init / TIFF bloat | **99 ms & +31.8 MB** / **9.5×–192× smaller** |

Reproduce: `./ShotSnap.app/Contents/MacOS/ShotSnap --self-test` (`start=5.3 MB`, `peak=39.2 MB` RSS; `1:1`, `4:5`, `16:9` verified).

---

## Layout

```text
Sources/ShotSnap/   # main, AppDelegate, Config, HotkeyMonitor, OverlayController,
                    # CaptureEngine, ImageStyler, PostCleaner, TextOCR,
                    # PinnedWindow, QuickEditor, SoundAndSave, PreviewToast
scripts/            # generate_icon.swift (Retina AppIcon.icns)
assets/demo.gif     # README demo GIF
build.sh            # Build, package & sign ShotSnap.app
```

---

## License

[MIT License](LICENSE) © 2026 dadg-tech.
