# ShotSnap

**Press `⌘⇧2`. Drag. Done — a studio-grade screenshot is already pasted into your chat.**

No editor popups. No temp files. No Electron bloat. No focus bounce when pasting into the active app.  
**Measured: 300 KB app bundle. 13 MB idle physical footprint. ~23–38 ms to style and encode a chat-window capture on Apple Silicon.**

ShotSnap brings native macOS capture to an instant publishing workflow. Its default `⌘⇧2` leaves Apple's `⌘⇧4` untouched, and everything runs on Apple frameworks (`AppKit`, `ScreenCaptureKit`, `CoreGraphics`, `ImageIO`, `Vision`).

---

## Why ShotSnap Exists

Every time you send a screenshot in Slack, Discord, Telegram, Linear, or a PR review, existing tools make you choose between **ugly & fast** or **pretty & slow**:

- **Raw `⌘⇧4`** gives you sharp, unstyled rectangles dumped onto your Desktop (or trapped in a floating thumbnail you have to wait on and drag).
- **Heavy screenshot suites** add dozens of MBs of GPU/Electron caches, background daemons, temp files, modal editors, and extra clicks between pressing the hotkey and hitting Enter.
- **Scripted folder watchers** write to disk first, race with macOS's thumbnail animation, and lose native window picking and live preview.

**ShotSnap closes the gap:** capture with the same drag gesture as macOS, then deliver rounded corners, crisp shadows, subtle hairline borders, and optional gradient frames straight into your active input box — or route the screenshot to a chat app you choose.

---

## The Zero-Bounce Native Pipeline

Most screenshot tools intercept your capture, yank focus into their own window, render through heavy GPU/browser stacks, write PNG/TIFF duplicates to disk or the pasteboard, and then try to bounce focus back to your chat app with fragile `sleep()` timers.

ShotSnap eliminates every unnecessary hop:

```text
⌘⇧2 by default (CGEventTap, ns-level fast path)
  └─▶ Per-screen non-activating NSPanel overlay
        • The capture overlay leaves focus in your current app
        • Window bounds snapshotted once (no per-frame polling)
        • Dirty-rect invalidation only (never redraws full 5K/6K screen)
        • Space toggles region ↔ window highlight mode; Esc cancels
  └─▶ One-shot ScreenCaptureKit capture (SCScreenshotManager)
        • Zero persistent background SCStream
        • Excludes ShotSnap's own PID — zero hide/sleep flicker
        • Native Retina backingScaleFactor, optional cursor
  └─▶ Optional cleanup (uniform margins and social feed clutter)
  └─▶ CoreGraphics + ImageIO styling (off main thread, inside autoreleasepool)
        • No CoreImage CIContext, no Metal shader cache, no NSImage/TIFF hop
        • Rounded corners + drop shadow + 0.5 pt hairline border + optional gradient
        • Encodes directly into a single dynamically growing NSMutableData
  └─▶ Single public.png write to NSPasteboard.general
        • No uncompressed TIFF copy (9.5×–192× smaller clipboard payload)
  └─▶ Optional auto-paste via ⌘V
        • Paste into the active app without switching, or route to a chosen app
  └─▶ Optional interactive preview pill with hover-paused 5 s auto-dismiss
        • Switch themes, toggle cleanup, copy, send, or drag out the thumbnail
        • Panel and image buffers are released on dismiss
```

### Engineering Details That Keep It Razor-Thin

- **0 third-party dependencies:** `otool -L` links strictly to Apple system frameworks.
- **0 idle UI:** Overlay panels and preview pills are allocated on demand and released completely (`orderOut` + `contentView = nil` + `autoreleasepool`) after every shot.
- **0 background streams:** `SCScreenshotManager.captureImage` captures a single frame only when you release the mouse.
- **0 disk clutter:** Pixels move strictly in RAM from `ScreenCaptureKit` → `CGContext` → `ImageIO` → `NSPasteboard`.
- **Self-healing hotkey tap:** Automatically re-enables its `CGEventTap` if macOS emits `.tapDisabledByTimeout` or `.tapDisabledByUserInput`.
- **Native Launch at Login:** Uses `SMAppService.mainApp` (macOS 13+).

---

## How ShotSnap Compares

| Capability | **ShotSnap** | macOS `⌘⇧4` | Electron / Web Tools | Folder-Watcher Scripts | Paid Pro Suites (CleanShot X / Xnapper / Shottr)* |
| --- | :---: | :---: | :---: | :---: | :---: |
| Customizable capture hotkey | **Yes** (`⌘⇧2` by default; optional `⌘⇧4` override) | Yes | Usually separate hotkey | Uses macOS capture | Usually separate / remapped |
| Built-in styling (corners, shadow, border, gradient) | **Yes** | No | Yes | Depends on CLI tool | Yes |
| Auto-pastes straight into the active chat without focus bounce | **Yes** (non-activating overlay) | No | Rare / slow | Fragile (`sleep` + `activate`) | Partial / manual paste |
| Zero temp files written to disk | **Yes** | Clipboard mode only | Often writes temp files | No (disk round-trip) | Varies |
| Zero persistent `SCStream` / GPU context | **Yes** | Yes | No (Chromium + GPU) | Yes | Varies |
| App bundle size | **300 KB** | System | Typically 150–300+ MB | Script + runtime deps | Typically 10–120 MB |
| Idle physical memory (`footprint`) | **13 MB** | System | Typically 200–500+ MB | Low + interpreter spike | Varies by UI stack |
| Open source & zero dependencies | **Yes (Swift 6)** | No | Varies | Yes | Mostly closed / paid |

*\*Competitor rows reflect architectural categories and typical published packaging rather than local side-by-side binary measurements — only ShotSnap and Apple framework baselines below were measured directly on this machine.*

### Comparison with Open-Source Alternatives

| Feature | **ShotSnap** | **Flameshot** (Qt/C++) | **Ksnip** (Qt/C++) | **ShareX** (.NET) | **Ray.so / Carbon / Web Beautifiers** | **screencapture + ImageMagick** |
| --- | :---: | :---: | :---: | :---: | :---: | :---: |
| macOS native (Swift/AppKit) | **Yes** | No (Qt) | No (Qt) | Windows only | No (browser) | CLI only |
| Zero third-party deps | **Yes** | No (Qt libs) | No (Qt libs) | No (.NET) | No (Node/browser) | No (ImageMagick) |
| Auto-beautify (shadow, corners, gradient) | **Yes** | No | No | Basic borders | Yes (manual upload) | Scriptable |
| Smart post UI cleanup (sidebars, banners, likes) | **Yes** (on-device Vision) | No | No | No | No | No |
| Instant clipboard / target-app paste | **Yes** | Clipboard | Clipboard | Yes (Windows) | Manual download/copy | Scriptable |
| Quick redact / pixelate + arrow annotation | **Yes** (pure CoreGraphics) | **Strong** | **Strong** | **Strong** | No | No |
| Aspect ratio framing (`Auto`, `1:1`, `4:5`, `16:9`) | **Yes** | No | No | No | **Yes** | Scriptable |
| Built-in OCR text copy | **Yes** (Vision EN/RU) | No | No | **Yes** (Windows) | No | No |
| Pin screenshot on top of screen | **Yes** (floating, resizable) | **Yes** | **Yes** | **Yes** | No | No |
| URL scheme trigger (`shotsnap://capture`) | **Yes** | CLI | CLI | CLI | No | CLI |
| Scrolling / full-page capture | Not yet | No | No | **Yes** (Windows) | No | No |

---

## Benchmark Analysis

Measured locally on **Apple M4 Pro (24 GB RAM), macOS 27.3, Swift 6.4.4 (`-O -whole-module-optimization`)**.

### 1. Footprint & Bundle Size (Real Release Build)

| Metric | Measured Value | How It Was Measured |
| --- | ---: | --- |
| `.app` bundle size (signed) | **300 KB** | `du -sh ShotSnap.app` |
| Idle physical memory footprint | **13 MB** | `footprint <pid>` (16 KB pages) |
| Idle RSS (incl. mapped Apple shared libs) | **38.8 MB** | `ps -o rss` (`39712 KB`) |
| External dynamic libraries | **0** | `otool -L ShotSnap.app/Contents/MacOS/ShotSnap` |
| CLI startup RSS (pre-capture) | **5.3 MB** | `ShotSnap --self-test` (`mach_task_basic_info`) |
| Peak RSS after 6 consecutive Retina encodes | **34.0 MB** | `ShotSnap --self-test` (flat: `33.8 → 34.0 MB`, no leak) |

### 2. Pipeline Latency: ShotSnap vs. Alternative Native Pipelines

Apples-to-apples micro-benchmark (`n = 10` runs after 1 warmup per resolution, identical output styling — rounded corners, soft shadow, optional gradient, DPI metadata, PNG output):

| Resolution (`in → out`) | Raw RGBA / TIFF Size | ShotSnap `CG + ImageIO` **Clean** (p50 / p95) | ShotSnap `CG + ImageIO` **Ocean** (p50 / p95) | `NSImage + NSBitmapImageRep` **Ocean** (p50 / p95) |
| --- | ---: | ---: | ---: | ---: |
| **800×500 → 992×692** (small card) | 2.62 MB | **7.2 ms** / 7.4 ms (`27.2 KB`) | **14.5 ms** / 14.9 ms (`281.4 KB`) | 15.7 ms / 16.0 ms (`280.3 KB`, **1.08× slower**) |
| **1600×1000 → 1792×1192** (chat window) | 8.15 MB | **23.0 ms** / 23.4 ms (`53.9 KB`) | **38.2 ms** / 39.1 ms (`528.2 KB`) | 41.1 ms / 41.6 ms (`523.7 KB`, **1.07× slower**) |
| **2880×1800 → 3072×1992** (full Retina) | 23.34 MB | **69.3 ms** / 71.6 ms (`124.7 KB`) | **101.5 ms** / 107.1 ms (`954.3 KB`) | 108.2 ms / 124.7 ms (`939.3 KB`, **1.07× slower**) |

### 3. Why Skipping `CoreImage` and TIFF Matters

1. **`CIContext` tax avoided:** Initializing a GPU-backed `CIContext` and running a single blur pass on `1600×1000` cost **99.0 ms cold latency** and **+31.8 MB RSS** in the same benchmark process. Staying in pure `CoreGraphics` keeps idle footprint at **13 MB** and eliminates first-shot GPU stalls.
2. **Clipboard bloat eliminated:** Many macOS apps write both PNG and uncompressed TIFF to `NSPasteboard`. Writing only `public.png` cuts clipboard payloads dramatically:
   - `800×500`: `2.62 MB` raw RGBA → **`27.2 KB` Clean PNG (98× smaller)** / `281.4 KB` gradient (**9.5× smaller**)
   - `1600×1000`: `8.15 MB` raw RGBA → **`53.9 KB` Clean PNG (155× smaller)** / `528.2 KB` gradient (**15.8× smaller**)
   - `2880×1800`: `23.34 MB` raw RGBA → **`124.7 KB` Clean PNG (192× smaller)** / `954.3 KB` gradient (**25.0× smaller**)
3. **Predictable tail latency:** Direct `CGContext` + `ImageIO` avoids `NSImage.tiffRepresentation` round-trips, cutting p95 tail latency on full Retina captures from `124.7 ms` down to **`107.1 ms` (−14%)**.

### 4. Per-Theme End-to-End Self-Test (`1600×1000 → 1792×1192`)

Output from `./ShotSnap.app/Contents/MacOS/ShotSnap --self-test`:

```text
clean       1792x1192    54.0 KB   33.7 ms  rss=25.8 MB
graphite    1792x1192   505.5 KB   42.3 ms  rss=30.2 MB
ocean       1792x1192   529.1 KB   40.3 ms  rss=33.8 MB
sunset      1792x1192   526.0 KB   39.5 ms  rss=33.9 MB
aurora      1792x1192   528.6 KB   39.2 ms  rss=34.0 MB
light       1792x1192   494.6 KB   37.8 ms  rss=34.0 MB
zero-pad    1600x1000    31.3 KB  OK
RSS start=5.3 MB peak=34.0 MB end=34.1 MB
```

> **Note on PNG sizes:** `Clean` (transparent background + soft shadow) compresses ~10× smaller than gradient themes because `CoreGraphics` linear gradients produce smooth per-pixel dithering across the entire frame. If you care most about instant chat uploads and minimal bandwidth, choose **Clean**; if you want editorial framing for docs, posts, or announcements, pick **Ocean**, **Graphite**, **Sunset**, **Aurora**, or **Minimal Light**.

---

## Features & Controls

Accessible from the `camera.viewfinder` menu-bar icon:

- **Capture Styled Screenshot (`⌘⇧2`)** — drag a region, press **`Space`** to toggle window highlight mode, and press **`Esc`** or right-click to cancel. Choose `⌥⇧4`, `⌃⇧4`, a `⌘⇧4` override, or **Off** instead. The default leaves native `⌘⇧4` untouched.
- **Smart Post Cleaner** — capture the post without the feed clutter. `autoTrimUniformMargins` strips uniform outer margins; [`PostCleaner.swift`](Sources/ShotSnap/PostCleaner.swift) detects full-height vertical dividers to remove left or right sidebars (such as X/Twitter's Trending or NFL column), strips top banners like `Показать N постов`, `Show N posts`, and `New posts`, and crops bottom engagement bars using English/Russian keywords and icon-and-counter rows grouped by vertical position, such as `💬 42  🔁 12  ♡ 757`.
- **Target Chat App Routing** — use **Paste Into** to send to the active app, Telegram, Slack, Discord, Messages, WhatsApp, Signal, or **Choose App…**.
- **Interactive Preview Pill** — hover to pause the 5 s auto-dismiss. Try six live theme swatches, flip between **Clean** and **Raw**, extract text (**OCR**), **Pin** on top of screen, **Edit** (pixelate redact + vector arrows + colors + undo), reveal in **Finder**, **Copy**, **Send → \<App\>**, or drag out the thumbnail. Dismissing the pill releases its image buffers.
- **Background Themes:** Clean (Shadow Only), Graphite, Ocean, Sunset, Aurora, Minimal Light.
- **Padding Presets:** None (`0 pt`), Compact (`24 pt`), Balanced (`48 pt`), Spacious (`72 pt`).
- **Aspect Ratio Framing:** `Auto`, `1:1` (Square), `4:5` (Portrait / Feed), `16:9` (Widescreen) — crop-free symmetric expansion.
- **Automation URL Scheme:** `shotsnap://capture` (supports `?theme=clean|graphite|ocean|sunset|aurora|light&ratio=auto|1:1|4:5|16:9&clean=0|1`).
- **Toggles:** Auto-Paste (`⌘V`), Save Copy (Same Folder as `⌘⇧4`), Shutter Sound, Show Preview Pill, Include Cursor, Launch at Login.
- **Native Retina App Icon:** [`scripts/generate_icon.swift`](scripts/generate_icon.swift) generates `AppIcon.icns`.
- **Live Memory Readout:** Shown directly in the menu once permissions are granted.

> **First shot with cleanup:** Vision's `.accurate` OCR (`ru-RU`, `en-US`) pays a one-time model load on the first shot that uses it. Once warm, OCR on the bottom strip took ~44 ms on M4 Pro. This is separate from the styling and encoding benchmarks above.

---

## Requirements & Quick Start

- macOS 14.0+ (uses `SCScreenshotManager`)
- Swift 6 / Xcode Command Line Tools

```bash
./build.sh
open ShotSnap.app
```

Grant the two standard macOS permissions from the menu bar:

1. **Screen Recording** — required by `ScreenCaptureKit` to capture regions/windows.
2. **Accessibility** — required to listen for the selected capture hotkey via `CGEventTap` and send `⌘V`.

*(If the hotkey doesn't activate after you first grant Accessibility, relaunch ShotSnap.)*

**Permissions that survive rebuilds:** `build.sh` automatically signs with your local **Apple Development** identity when available, so macOS Screen Recording and Accessibility grants persist across rebuilds. Without one, it falls back to ad-hoc signing and macOS may ask again.

### Reproduce the Self-Test Locally

```bash
./ShotSnap.app/Contents/MacOS/ShotSnap --self-test
```

Verifies every theme, PNG magic headers, output dimensions, zero-padding edge case, per-theme encode latency, and RSS memory with zero permissions required.

---

## Project Layout

```text
Sources/ShotSnap/
  main.swift              # Entry point (.accessory LSUIElement + --self-test fast path)
  AppDelegate.swift       # Menu bar UI, permissions, SMAppService, capture orchestration
  Config.swift            # UserDefaults-backed hotkey, routing, themes, padding, toggles
  HotkeyMonitor.swift     # Low-overhead CGEventTap (configurable shortcut, Esc, Space) + synthetic ⌘V
  OverlayController.swift # Per-screen non-activating NSPanel + dirty-rect mask + window snap
  CaptureEngine.swift     # One-shot ScreenCaptureKit capture + Quartz/AppKit coordinate mapping
  ImageStyler.swift       # Pure CoreGraphics composite, aspect framing + ImageIO PNG encoder
  PostCleaner.swift       # Sidebar divider detection + strip OCR for feed banners and engagement bars
  TextOCR.swift           # On-device Vision text extraction (EN/RU)
  PinnedWindow.swift      # Draggable, aspect-locked floating pinned screenshot windows
  QuickEditor.swift       # Pure CoreGraphics pixelate redaction + vector arrow editor
  SoundAndSave.swift      # Native shutter sound + com.apple.screencapture atomic saving
  PreviewToast.swift      # Interactive hover-paused preview (OCR, Pin, Edit, Finder, Copy, Send)
scripts/
  generate_icon.swift     # Generates the native Retina AppIcon.icns
Package.swift             # SwiftPM manifest (macOS 14+, strict concurrency, release -O)
build.sh                  # Packages and signs ShotSnap.app with Apple Development or ad-hoc fallback
```
