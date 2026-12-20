# ShotSnap

**Press `⌘⇧2`. Drag. Done — a studio-grade screenshot is already pasted into your chat.**

No modal editors. No Electron bloat. No temp files. No focus bounce when pasting into Slack, Discord, Telegram, Linear, or a PR review.

> **`1.8 MB`** signed `.app` (incl. Retina icon) · **`13 MB`** idle physical footprint · **`~27–40 ms`** style + PNG encode · **`0`** third-party dependencies

Built in pure **Swift 6** on native Apple frameworks (`AppKit`, `ScreenCaptureKit`, `CoreGraphics`, `ImageIO`, `Vision`) — zero `CoreImage`, zero Metal shader caches, zero external dylibs. Default `⌘⇧2` leaves macOS's native `⌘⇧4` untouched.

---

## 30-Second Install

Requires **macOS 14.0+** and **Swift 6 / Xcode Command Line Tools**.

```bash
git clone https://github.com/dadg-tech/ShotSnap.git
cd ShotSnap
./build.sh
ditto ShotSnap.app /Applications/ShotSnap.app
open /Applications/ShotSnap.app
```

**Persistent signing:** `build.sh` automatically signs with your local **Apple Development** identity when available (falling back to ad-hoc signing), so macOS permissions survive rebuilds without re-prompting.

### Grant the Two Permissions

Open the `camera.viewfinder` menu-bar icon and grant:

1. **Screen Recording** — lets `ScreenCaptureKit` capture your selected region or window on demand.
2. **Accessibility** — lets `CGEventTap` listen for `⌘⇧2` and send synthetic `⌘V` for instant auto-paste.

*(The menu bar icon switches automatically from `⚠` to `camera.viewfinder` once ready.)*

### Optional: Launch at Login

Toggle **Launch at Login** directly in the ShotSnap menu bar (`SMAppService.mainApp`), or install a LaunchAgent in one block:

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

## Why ShotSnap Wins: The Zero-Bounce Native Pipeline

Every time you share a screenshot, existing tools force a bad trade: **ugly & fast** (`⌘⇧4` raw rectangles) or **pretty & slow** (heavy Electron/Qt suites that steal focus, spin up GPU contexts, dump temp files, and make you click through an editor before you can hit Enter).

ShotSnap eliminates every unnecessary hop:

```text
⌘⇧2 (CGEventTap, nanosecond fast path; Esc cancels, Space snaps windows)
  └─▶ Non-activating per-screen NSPanel overlay
        • Never steals focus from your active chat or editor
        • Snapshots window bounds once — zero per-frame polling
        • Dirty-rect invalidation only (never redraws a full 5K/6K display)
        • Top-center hint pill + native white camera-flash pulse + Screen Capture.aif
  └─▶ One-shot ScreenCaptureKit capture (SCScreenshotManager)
        • Zero persistent background SCStream
        • Excludes ShotSnap's own PID — zero hide/sleep flicker
        • Native Retina backingScaleFactor, optional cursor
  └─▶ Optional Smart Post Cleaner (PostCleaner.swift)
        • Auto-trims uniform margins, sidebars (X/Twitter Trending/NFL),
          top feed banners, and bottom engagement rows
  └─▶ Pure CoreGraphics + ImageIO styling (off main thread, inside autoreleasepool)
        • No CoreImage CIContext, no Metal shader cache, no NSImage/TIFF hop
        • Rounded corners, drop shadow, 0.5 pt hairline border, gradient & aspect framing
        • Encodes directly into a single NSMutableData PNG buffer
  └─▶ Single public.png write to NSPasteboard.general
        • Skips uncompressed TIFF (9.5×–192× smaller clipboard payload)
        • Optional atomic save to your com.apple.screencapture folder (RENAME_EXCL)
  └─▶ Instant ⌘V auto-paste (active app or routed target app)
  └─▶ Interactive Preview Pill (hover pauses 5 s auto-dismiss)
        • Click thumbnail to open in Preview, drag to share, or switch themes / Clean / Raw
        • OCR, Pin, Edit, Finder, Copy, Send — releases all buffers on dismiss
```

### Built for Zero Overhead

- **0 third-party dependencies:** `otool -L` links strictly to Apple system frameworks.
- **0 idle UI:** Overlays and preview pills are created on demand and torn down (`orderOut` + `contentView = nil` + `autoreleasepool`) after every capture.
- **0 background streams:** `SCScreenshotManager.captureImage` captures a single frame only when you release the mouse.
- **Collision-safe native saving:** Writes atomically (`renamex_np(..., RENAME_EXCL)`) to your exact macOS screenshot directory (`com.apple.screencapture` `location-screenshot` → `location` → `~/Desktop`) as `Screenshot YYYY-MM-DD at HH.MM.SS.png`.
- **Self-healing hotkey tap:** Automatically re-enables its `CGEventTap` if macOS emits `.tapDisabledByTimeout` or `.tapDisabledByUserInput`.

---

## Comparison with Open-Source Alternatives

| Capability | **ShotSnap** | **Flameshot** (Qt/C++) | **Ksnip** (Qt/C++) | **ShareX** (.NET) | **Ray.so / Carbon** (Web) | **Kap** (Electron) | **`screencapture` + ImageMagick** (CLI) |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Primary focus | Instant styled screenshots | Annotated screenshots | Annotated screenshots | Capture & upload suite | Code/image beautifier | Screen video / GIF | Scripted CLI capture |
| Native macOS (Swift/AppKit) | **Yes** | No (Qt) | No (Qt) | Windows only | No (browser) | No (Electron) | CLI only |
| Zero third-party deps | **Yes** | No (Qt libs) | No (Qt libs) | No (.NET) | No (browser/Node) | No (Chromium/Node) | No (ImageMagick) |
| Auto-beautify (corners, shadow, border, gradient) | **Yes** | No | No | Basic borders | **Yes** (manual upload) | No | Scriptable |
| Smart post cleaner (sidebars, banners, likes) | **Yes** (on-device Vision) | No | No | No | No | No | No |
| Zero-bounce auto-paste / app routing | **Yes** | Clipboard | Clipboard | Yes (Windows) | Manual download/copy | No | Scriptable |
| Aspect ratio framing (`Auto`, `1:1`, `4:5`, `16:9`) | **Yes** (crop-free) | No | No | No | **Yes** | No | Scriptable |
| Built-in OCR text copy | **Yes** (Vision EN/RU) | No | No | **Yes** (Windows) | No | No | No |
| Quick redact (pixelate) + vector arrows | **Yes** (CoreGraphics) | **Strong** | **Strong** | **Strong** | No | No | No |
| Pin floating screenshot on top | **Yes** (resizable) | **Yes** | **Yes** | **Yes** | No | No | No |
| URL scheme / automation trigger | **`shotsnap://`** | CLI | CLI | CLI | No | Plugins | CLI |
| Screen recording / GIF | No | No | No | **Yes** (Windows) | No | **Yes** | No |

*Note: Competitor columns reflect documented architecture and feature sets — no competitor binaries were benchmarked locally on this machine. All performance numbers below are measured directly on ShotSnap and Apple's native frameworks.*

---

## Measured Benchmark Analysis

Measured locally on **Apple M4 Pro (24 GB RAM), macOS 27.3, Swift 6.4.4 (`-O -whole-module-optimization`)**.

### 1. Bundle Size & Memory Footprint

| Metric | Measured Value | Measurement Command / Context |
| --- | ---: | --- |
| Signed `.app` bundle (current, incl. Retina `AppIcon.icns`) | **1.8 MB** | `du -sh ShotSnap.app` |
| Core binary bundle (pre-icon / pre-v3 baseline) | **300 KB** | `du -sh ShotSnap.app` (core release build) |
| Idle physical memory footprint | **13 MB** | `footprint <pid>` |
| Idle RSS (incl. mapped Apple shared libs) | **38.8 MB** | `ps -o rss` |
| External dynamic libraries | **0** | `otool -L ShotSnap.app/Contents/MacOS/ShotSnap` |
| `--self-test` startup RSS → peak RSS (v3) | **5.3 MB → 39.2 MB** | `./ShotSnap.app/Contents/MacOS/ShotSnap --self-test` |

### 2. Core Styling & Encoding Micro-Benchmark (`n = 10`, p50 / p95)

Identical styling output (rounded corners, soft shadow, optional gradient, DPI metadata, PNG encode) comparing ShotSnap's direct `CGContext + ImageIO` pipeline against standard `NSImage + NSBitmapImageRep`:

| Resolution (`in → out`) | Raw RGBA Size | ShotSnap **Clean** (p50 / p95) | ShotSnap **Ocean** (p50 / p95) | `NSImage + NSBitmapImageRep` **Ocean** (p50 / p95) |
| --- | ---: | ---: | ---: | ---: |
| **800×500 → 992×692** | 2.62 MB | **7.2 / 7.4 ms** (`27.2 KB`) | **14.5 / 14.9 ms** (`281.4 KB`) | 15.7 / 16.0 ms (**1.08× slower**) |
| **1600×1000 → 1792×1192** | 8.15 MB | **23.0 / 23.4 ms** (`53.9 KB`) | **38.2 / 39.1 ms** (`528.2 KB`) | 41.1 / 41.6 ms (**1.07× slower**) |
| **2880×1800 → 3072×1992** | 23.34 MB | **69.3 / 71.6 ms** (`124.7 KB`) | **101.5 / 107.1 ms** (`954.3 KB`) | 108.2 / 124.7 ms (**1.07× slower**, **−14% p95 tail**) |

### 3. Avoided Framework Taxes

- **No `CoreImage` `CIContext` tax:** Initializing a GPU-backed `CIContext` + single blur pass on `1600×1000` added **+31.8 MB RSS** and **99.0 ms cold init** in the same process. Staying in pure `CoreGraphics` eliminates first-shot GPU stalls.
- **No uncompressed TIFF on the clipboard:** Writing strictly `public.png` to `NSPasteboard` cuts clipboard payload by **9.5×–192×** vs. raw RGBA/TIFF (`23.34 MB → 124.7 KB` Clean PNG on full Retina).
- **Honest note on Vision OCR:** `Vision` `.accurate` (`ru-RU`, `en-US`) pays a one-time cold model load on first use (ShotSnap starts lazy warm-up while you drag); warm bottom-strip OCR takes **~44 ms** on M4 Pro.

### 4. Latest v3 `--self-test` Results (`1600×1000 → 1792×1192`)

| Preset / Framing | Output Size | Encode Time | Payload |
| --- | ---: | ---: | ---: |
| **Clean** | `1792×1192` | **27.0 ms** | `54.0 KB` |
| **Graphite** | `1792×1192` | **38.1 ms** | `505.5 KB` |
| **Ocean** | `1792×1192` | **39.7 ms** | `529.1 KB` |
| **Sunset** | `1792×1192` | **39.2 ms** | `526.0 KB` |
| **Aurora** | `1792×1192` | **39.1 ms** | `528.6 KB` |
| **Minimal Light** | `1792×1192` | **38.5 ms** | `494.6 KB` |
| **Aspect `1:1`** | `1792×1792` | Verified | Crop-free |
| **Aspect `4:5`** | `1792×2240` | Verified | Crop-free |
| **Aspect `16:9`** | `2120×1192` | Verified | Crop-free |

*Process RSS: `start=5.3 MB`, `peak=39.2 MB`.*

---

## Features & Controls

Everything lives cleanly in the `camera.viewfinder` menu-bar icon:

- **Configurable Hotkey** — `⌘⇧2` by default (keeps native `⌘⇧4` untouched), or switch to `⌥⇧4`, `⌃⇧4`, `⌘⇧4` override, or **Off**. Press `Space` mid-drag to snap windows; `Esc` or right-click cancels.
- **Smart Post Cleaner (`PostCleaner.swift`)** — auto-trims uniform outer margins, detects full-height vertical dividers to crop sidebars (e.g., X/Twitter Trending/NFL columns), strips top feed banners (`Показать N постов`, `Show N posts`, `New posts`), and removes bottom engagement bars (EN/RU keywords + Y-grouped icon+counter rows).
- **Interactive Preview Pill (`PreviewToast.swift`)** — hover pauses the 5 s auto-dismiss. Click the thumbnail to open in **Preview.app**, drag it directly into any app, switch live between all **6 theme swatches** (`Clean`, `Graphite`, `Ocean`, `Sunset`, `Aurora`, `Minimal Light`), flip **Clean / Raw**, run **OCR** (EN/RU text copy), **Pin** as a floating draggable/resizable window, **Edit** (pure-CoreGraphics pixelate redact + vector arrows + 4 colors + undo), reveal in **Finder**, **Copy**, or **Send → \<App\>**.
- **Aspect Ratio Framing** — `Auto`, `1:1`, `4:5`, `16:9` via crop-free symmetric expansion.
- **Native Polish** — authentic macOS shutter sound (`Screen Capture.aif`), white camera-flash pulse, top-center hint pill, and live memory readout in the menu.

### URL Scheme Automation

Trigger captures from Raycast, Alfred, Shortcuts, Hammerspoon, or shell scripts:

```bash
open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1"
```

Supported parameters:
- `theme`: `clean` | `graphite` | `ocean` | `sunset` | `aurora` | `light`
- `ratio`: `auto` | `1:1` | `4:5` | `16:9`
- `clean`: `0` | `1`

### Reproducible Self-Test

Verify every theme, aspect ratio, PNG header, encode latency, and RSS locally with zero permissions required:

```bash
./ShotSnap.app/Contents/MacOS/ShotSnap --self-test
```

---

## Project Layout

```text
Sources/ShotSnap/
  main.swift              # Entry point (.accessory LSUIElement + --self-test fast path)
  AppDelegate.swift       # Menu bar UI, permissions, SMAppService, capture orchestration
  Config.swift            # UserDefaults-backed hotkey, routing, themes, padding, toggles
  HotkeyMonitor.swift     # Self-healing CGEventTap (hotkey, Esc, Space) + synthetic ⌘V
  OverlayController.swift # Per-screen non-activating NSPanel + dirty-rect mask + window snap
  CaptureEngine.swift     # One-shot ScreenCaptureKit capture + Quartz/AppKit coordinate mapping
  ImageStyler.swift       # Pure CoreGraphics composite, aspect framing + ImageIO PNG encoder
  PostCleaner.swift       # Margin trim, sidebar divider crop + strip OCR for feed/engagement bars
  TextOCR.swift           # On-device Vision text extraction (EN/RU)
  PinnedWindow.swift      # Draggable, aspect-locked floating pinned screenshot windows
  QuickEditor.swift       # Pure CoreGraphics pixelate redaction + vector arrow editor
  SoundAndSave.swift      # Native shutter sound + com.apple.screencapture atomic saving
  PreviewToast.swift      # Interactive hover-paused preview pill (themes, OCR, Pin, Edit, Send)
scripts/
  generate_icon.swift     # Generates the native Retina AppIcon.icns
Package.swift             # SwiftPM manifest (macOS 14+, Swift 6, release -O)
build.sh                  # Builds, packages, and signs ShotSnap.app (Apple Development / ad-hoc)
```
