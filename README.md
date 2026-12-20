# ShotSnap

**Press `⌘⇧4`. Drag. Done — a studio-grade screenshot is already pasted into your chat.**

No editor popups. No temp files. No Electron bloat. No focus stealing.  
**300 KB app bundle. 13 MB idle physical footprint. ~23–38 ms from capture to clipboard on Apple Silicon.**

ShotSnap turns macOS's muscle-memory `⌘⇧4` shortcut into an instant, zero-friction publishing pipeline built 100% on native Apple frameworks (`AppKit`, `ScreenCaptureKit`, `CoreGraphics`, `ImageIO`).

---

## Why ShotSnap Exists

Every time you send a screenshot in Slack, Discord, Telegram, Linear, or a PR review, existing tools make you choose between **ugly & fast** or **pretty & slow**:

- **Raw `⌘⇧4`** gives you sharp, unstyled rectangles dumped onto your Desktop (or trapped in a floating thumbnail you have to wait on and drag).
- **Heavy screenshot suites** add dozens of MBs of GPU/Electron caches, background daemons, temp files, modal editors, and extra clicks between pressing the hotkey and hitting Enter.
- **Scripted folder watchers** write to disk first, race with macOS's thumbnail animation, and lose native window picking and live preview.

**ShotSnap closes the gap completely:** it keeps the speed and muscle memory of `⌘⇧4`, keeps focus pinned inside your chat app, and delivers rounded corners, crisp macOS drop shadows, subtle hairline borders, and optional gradient frames straight into your active input box — before your hand leaves the trackpad.

---

## The Zero-Bounce Native Pipeline

Most screenshot tools intercept your capture, yank focus into their own window, render through heavy GPU/browser stacks, write PNG/TIFF duplicates to disk or the pasteboard, and then try to bounce focus back to your chat app with fragile `sleep()` timers.

ShotSnap eliminates every unnecessary hop:

```text
⌘⇧4 (CGEventTap, ns-level fast path)
  └─▶ Per-screen non-activating NSPanel overlay
        • Focus NEVER leaves your chat app
        • Window bounds snapshotted once (no per-frame polling)
        • Dirty-rect invalidation only (never redraws full 5K/6K screen)
        • Space toggles region ↔ window highlight mode; Esc cancels
  └─▶ One-shot ScreenCaptureKit capture (SCScreenshotManager)
        • Zero persistent background SCStream
        • Excludes ShotSnap's own PID — zero hide/sleep flicker
        • Native Retina backingScaleFactor, optional cursor
  └─▶ Pure CoreGraphics + ImageIO (off main thread, inside autoreleasepool)
        • No CoreImage CIContext, no Metal shader cache, no NSImage/TIFF hop
        • Rounded corners + drop shadow + 0.5 pt hairline border + optional gradient
        • Encodes directly into a single dynamically growing NSMutableData
  └─▶ Single public.png write to NSPasteboard.general
        • No uncompressed TIFF copy (9.5×–192× smaller clipboard payload)
  └─▶ Synthetic ⌘V posted straight into the still-focused chat app
        • Zero app switching, zero race conditions
  └─▶ Optional 2.4 s drag-out confirmation pill
        • Panel and image buffers are destroyed immediately on dismiss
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
| Keeps exact `⌘⇧4` muscle memory | **Yes** (intercepted) | Yes | Usually separate hotkey | Yes | Usually separate / remapped |
| Built-in styling (corners, shadow, border, gradient) | **Yes** | No | Yes | Depends on CLI tool | Yes |
| Auto-pastes straight into chat without focus bounce | **Yes** (non-activating overlay) | No | Rare / slow | Fragile (`sleep` + `activate`) | Partial / manual paste |
| Zero temp files written to disk | **Yes** | Clipboard mode only | Often writes temp files | No (disk round-trip) | Varies |
| Zero persistent `SCStream` / GPU context | **Yes** | Yes | No (Chromium + GPU) | Yes | Varies |
| App bundle size | **300 KB** | System | Typically 150–300+ MB | Script + runtime deps | Typically 10–120 MB |
| Idle physical memory (`footprint`) | **13 MB** | System | Typically 200–500+ MB | Low + interpreter spike | Varies by UI stack |
| Open source & zero dependencies | **Yes (Swift 6)** | No | Varies | Yes | Mostly closed / paid |

*\*Competitor rows reflect architectural categories and typical published packaging rather than local side-by-side binary measurements — only ShotSnap and Apple framework baselines below were measured directly on this machine.*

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

- **Capture Styled Screenshot (`⌘⇧4`)** — drag a region, press **`Space`** to toggle window highlight mode, **`Esc`** or right-click to cancel.
- **Background Themes:** Clean (Shadow Only), Graphite, Ocean, Sunset, Aurora, Minimal Light.
- **Padding Presets:** None (`0 pt`), Compact (`24 pt`), Balanced (`48 pt`), Spacious (`72 pt`).
- **Toggles:** Intercept `⌘⇧4`, Auto-Paste (`⌘V`), Show Preview Pill, Include Cursor, Launch at Login.
- **Live Memory Readout:** Shown directly in the menu once permissions are granted.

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
2. **Accessibility** — required to intercept `⌘⇧4` via `CGEventTap` and send `⌘V` to your active chat app.

*(After granting Accessibility for the first time, toggle **Intercept ⌘⇧4** off/on or relaunch ShotSnap so the event tap activates.)*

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
  Config.swift            # UserDefaults-backed themes, padding, toggles
  HotkeyMonitor.swift     # Low-overhead CGEventTap (⌘⇧4, Esc, Space) + synthetic ⌘V
  OverlayController.swift # Per-screen non-activating NSPanel + dirty-rect mask + window snap
  CaptureEngine.swift     # One-shot ScreenCaptureKit capture + Quartz/AppKit coordinate mapping
  ImageStyler.swift       # Pure CoreGraphics composite + ImageIO PNG encoder + self-test
  PreviewToast.swift      # Auto-dismissing drag-out confirmation pill (nil'd after 2.4 s)
Package.swift             # SwiftPM manifest (macOS 14+, strict concurrency, release -O)
build.sh                  # Builds, packages Info.plist, and ad-hoc signs ShotSnap.app
```
