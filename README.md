<p align="center">
  <img src="docs/assets/app-icon.png" width="88" alt="ShotSnap icon" />
</p>

<h1 align="center">ShotSnap</h1>

<p align="center">
  <strong>Studio-grade screenshots, GIFs, and MP4 clips on macOS — in one shortcut.</strong><br/>
  Native Swift 6 · 1.8 MB app · Zero dependencies · Built-in auto-updates · EN &amp; RU
</p>

<p align="center">
  <img src="assets/demo.gif" alt="ShotSnap Demo" width="760" />
</p>

---

## Install in 10 seconds

Requires **macOS 14.0+** (Apple Silicon). Leaves macOS's native `⌘⇧4` untouched.

```bash
brew install --cask dadg-tech/tap/shotsnap
xattr -cr /Applications/ShotSnap.app   # release builds are ad-hoc signed
open /Applications/ShotSnap.app
```

> **Built-in updates:** ShotSnap checks GitHub Releases automatically (or via **Check for Updates…** in the menu bar / **Settings → General**), verifies SHA-256, and updates itself in place.

---

## Why ShotSnap

| Feature | What you get |
| --- | --- |
| **Instant Styled Capture** | Press `⌘⇧2`, drag or snap a window, and get rounded corners, shadows, and clean framing automatically. |
| **Smart Element Capture** | Press `⌘⌥⇧2` to hover-select UI cards, posts, or articles — scroll or press `↑`/`↓` to step up/down the hierarchy. |
| **GIF & MP4 Clips + Trim** | Press `⌘⇧2` then `G` to record up to 24 fps, then trim start/end frames inline without leaving the preview. |
| **Smart Post Cleaner & OCR** | Strips noisy social UI chrome with Vision, or extracts EN/RU text to clipboard in one click. |
| **Zero-Friction Delivery** | Auto-copy, auto-save, auto-paste (`⌘V`) into your target chat app, or keep your clipboard completely untouched. |
| **Featherweight Native App** | Pure Swift 6 + AppKit/SwiftUI (`ScreenCaptureKit`, `CoreGraphics`, `Vision`). **1.8 MB** bundle, **0** third-party deps. |

---

## From capture to share in 3 steps

| 1. Select region, window, or element | 2. Switch background or trim inline | 3. Paste, drag, pin, or OCR |
| :---: | :---: | :---: |
| ![Select](docs/assets/step-select.png) | ![Style](docs/assets/step-ocean.png) | ![Ready](docs/assets/step-ready.png) |

---

## Themes & Backgrounds

Pick from **12 presets** (including Transparent, Wallpaper, Blurred Wallpaper, Iris, Apricot, Jade, Black Cherry) or any custom RGB color.

| Clean | Ocean | Sunset |
| :---: | :---: | :---: |
| ![Clean](docs/assets/theme-clean.png) | ![Ocean](docs/assets/theme-ocean.jpg) | ![Sunset](docs/assets/theme-sunset.jpg) |
| **Aurora** | **Graphite** | **Minimal Light** |
| ![Aurora](docs/assets/theme-aurora.jpg) | ![Graphite](docs/assets/theme-graphite.jpg) | ![Minimal Light](docs/assets/theme-light.jpg) |

---

## Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘⇧2` | Styled capture *(customizable in **Settings → Keyboard Shortcuts**)* |
| `⌘⌥⇧2` | Smart Element capture *(scroll or `↑` / `↓` to expand/shrink)* |
| `⌘⇧2` → `G` | Record GIF or MP4 clip *(`Space` to stop, `Esc` to cancel)* |
| `Space` / `Esc` | Toggle region ↔ window snap / Cancel |
| `Click` / `Drag` preview | Open in Preview / Drag directly into Slack, Telegram, or Discord |
| `⌘Z` / `⇧⌘Z` | Undo / redo in markup editor (pixelate, arrows, annotations) |
| `Fn + ⌃ + C` | Center Settings or markup editor on current display |

---

## ShotSnap vs Alternatives

| Capability | **ShotSnap** | **Flameshot** | **ShareX** | **Ray.so / Carbon** | **Kap** |
| --- | :---: | :---: | :---: | :---: | :---: |
| Native macOS (Swift/AppKit) | **Yes** | Qt | Win only | Web | Electron |
| Zero third-party deps | **Yes** | No | No | No | No |
| Auto-beautify + framing | **Yes** | No | Basic | **Yes** | No |
| Smart Element + Post Cleaner | **Yes** | No | No | No | No |
| GIF / MP4 + inline Trim | **Yes** | No | Yes | No | **Yes** |
| Instant auto-paste & OCR | **Yes** | No | Win | No | No |
| Built-in auto-updates | **Yes** | Manual | **Yes** | Web | **Yes** |

---

## Performance

Measured on Apple M4 Pro (Swift 6 `-O`, reproducible via `./ShotSnap.app/Contents/MacOS/ShotSnap --self-test`):

| Metric | ShotSnap |
| --- | ---: |
| Signed `.app` bundle / Core binary | **1.8 MB** / **300 KB** |
| Idle memory footprint | **13 MB** |
| External dynamic libraries (`otool -L`) | **0** |
| `1600×1000` styled render (Clean / Ocean) | **23 ms** / **38 ms** |

---

## ShotSnap X for iOS

**ShotSnap X** is an experimental iPhone shortcut that crops a screenshot of your X timeline to a single post, including its visible reaction counts. It runs entirely on your device in the Shortcuts app.

- **Capture a new screenshot** — Assign ShotSnap X to the Action button on a supported iPhone. Center a full post on screen, then press and hold the button.
- **Use an existing screenshot** — Open it in Photos, tap **Share**, and select the shortcut.

Review the full-resolution crop in Quick Look, then save or share it. If the shortcut can’t find a post, Quick Look shows the original screenshot.

See the [source and build instructions](Tools/ElementLab/README.md#shotsnap-x-auto-fast-plus-v2).

---

## Automation & Build from Source

Trigger captures from scripts, Raycast, or Shortcuts:

```bash
open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1"
```

<details>
<summary><strong>Build from source, permissions &amp; LaunchAgent</strong></summary>

```bash
git clone https://github.com/dadg-tech/ShotSnap.git
cd ShotSnap
./build.sh
ditto ShotSnap.app /Applications/ShotSnap.app
open /Applications/ShotSnap.app
```

- Grant **Screen Recording** and **Accessibility** in **Settings → General**.
- `build.sh` auto-signs with your **Apple Development** cert (fallback ad-hoc) so permissions survive rebuilds.
- Enable **Open at Login** in **Settings → General**, or run `swift test` (`SHOTSNAP_TEST_PANELS=1 swift test` to include floating preview tests).

</details>

---

## License

[MIT License](LICENSE) © 2026 dadg-tech.
