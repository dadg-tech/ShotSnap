# ShotSnap

**Press `⌘⇧2`, drag a region, and choose what happens after capture.**

> Screenshots, GIF and MP4 clips · No third-party dependencies

**Swift 6, AppKit and SwiftUI** (`ScreenCaptureKit`, `CoreGraphics`, `ImageIO`, `Vision`). Leaves macOS's native `⌘⇧4` untouched.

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

- Grant **Screen Recording** and **Accessibility** in **Настройки… → Основные** (Settings → General).
- `build.sh` auto-signs with your **Apple Development** cert (fallback ad-hoc) so permissions survive rebuilds.
- Enable **Запускать при входе** in **Основные** or use a LaunchAgent.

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

## Capture settings

ShotSnap follows the system language by default. Choose **Settings → General → Language** (**Настройки → Основные → Язык**) to switch between English and Russian.

Open the ShotSnap menu and choose **Capture Area**, **Capture Element**, or **Record Clip…**. **Repeat Capture** takes a fresh shot of the last area or element. **Recent Captures** lists up to ten saved files that still exist. **Open Captures Folder** opens the macOS screenshot folder.

Open **After Capture** (**После съёмки**) to change the three switches for future screenshots and clips. Choose **After Capture Settings…** at the bottom of that submenu for automatic paste and file options.

| Switch | Effect |
| --- | --- |
| Копировать в буфер | Leave the image or a clip file URL on the clipboard. |
| Сохранять файл | Save a permanent file in the macOS screenshot folder. Unsaved clips use temporary files. |
| Показывать превью | Show a floating preview for five seconds. Hover to pause the timer. |

**To keep your clipboard untouched**, switch off both **Копировать в буфер** and **Вставлять автоматически**. Saving works independently. Manual copy, paste and OCR still use the clipboard.

**Вставлять автоматически** sends ⌘V to the active or selected app. If copying is off, ShotSnap temporarily changes the clipboard and attempts to restore all previous items after 650 ms. It skips restoration if another copy intervenes. If it cannot back up the clipboard or reach the target, it leaves a preview for manual delivery. Receiving apps do not acknowledge ⌘V, so a slow app can read the restored contents instead. Clipboard managers may retain a temporary image or file link.

With all four actions off, the preview stays open without a timer. Starting a capture hides it. Cancelling or failing to capture brings back the previous preview and any open draft.

### Appearance

Set shared defaults in **Настройки… → Оформление**. Choose one of twelve backgrounds including transparent padding, Iris, Apricot, Jade and Black Cherry, or use the system RGB picker. The nine alignment positions redistribute the available space. The outer canvas stays rectangular and clips the shadow. Only the screenshot corners round. With automatic proportions and zero padding, the image keeps its processed dimensions. PNG supports transparency. JPEG, GIF and MP4 use white for transparent areas.

Click one of ten swatches in the floating panel to apply its background immediately to this shot or clip. Tools stay visible while it renders. Copy and paste wait for the current export. Open **Оформление** for all adjustments. In that editor, **Отмена** discards the draft and **Готово** applies it. Automatic copying updates only a clipboard entry still owned by ShotSnap. The edit never repeats automatic paste.

### Shortcuts

| Action | Result |
| --- | --- |
| **`⌘⇧2`** *(default)* | Styled capture (`⌥⇧4`, `⌃⇧4`, `⌘⇧4` override, custom shortcut or Off in **Настройки… → Сочетания клавиш**) |
| **`⌘⌥⇧2`** | Capture Element • hover and click a highlighted item |
| **Scroll or `↑` / `↓` in Element** | Expand to a parent or return to the child under the pointer |
| **`Space` in Element** | Switch to manual region selection |
| **`Space` / `Esc`** | Toggle region ↔ window snap / Cancel |
| **Click / drag thumbnail** | Open in **Preview.app** / Drag PNG directly into chat |
| **Hover pill** | Pause the timer and open **Оформление** for local changes |
| **⌘Z / ⇧⌘Z** | Undo / redo while the markup editor has focus |
| **Fn + Control + C** | Center Settings or the markup editor on its current display |
| **OCR / Pin / Pencil / Folder** | Copy EN/RU text / Float on top / Pixelate & arrows / Reveal file |

Use **Восстановить по умолчанию** in **Сочетания клавиш** to restore both capture shortcuts, including after disabling them.

**Capture Element** also runs from the menu bar. Grant Accessibility and Screen Recording.
ShotSnap uses the app's accessibility tree, so available blocks vary by site and browser.
Only the highlighted rectangle on the current display is captured, including any overlapping windows.
Smart selects the nearest suitable article or a high-confidence card. Otherwise it starts at the item under the pointer.
Scroll or use the arrow keys to change levels while the page stays in place. Nearly identical frames
and oversized wrappers that extend far outside their parent are skipped.
If no element or only the full area is available, press Space to drag a region or right-click to cancel.
Element captures skip automatic margin trimming and post cleanup. Use OCR to copy text. The eraser toggles post cleanup immediately for the current screenshot or clip. A filled eraser means cleanup is on. This preserves your margin trimming choice. Your usual save and auto-paste settings still apply.

**Record a clip:** Choose **Record Clip…** or press `⌘⇧2` then `G`. Choose GIF or MP4 in the segmented control and select the area. Pressing `G` again keeps clip mode active. Press `Space` to stop or `Esc` to cancel. Both formats capture up to 24 fps. GIF export samples up to 18 fps.

**Trim a clip:** Click **Trim** in the preview to open the macOS trimming timeline in the same panel. A temporary MP4 provides playback. Confirm to export the selected range from the original frames or cancel to keep the existing clip. Reopen Trim to adjust either end. Set the default export format in **Settings → Clips**.

**Wallpaper** uses the desktop image of the captured display. For macOS Aerials, ShotSnap reads the local wallpaper selection and uses a still frame matching the display orientation and light or dark appearance. **Wallpaper (Blurred)** softens only the background. Both fall back to Graphite if macOS provides no readable image. The URL theme values are `wallpaper` and `wallpaper-blur`.

**Automation:** `open "shotsnap://capture?theme=ocean&ratio=16:9&clean=1"`

---

## Pipeline

```text
⌘⇧2 (CGEventTap) → Non-activating NSPanel overlay (hint + flash + Screen Capture.aif)
  → One-shot ScreenCaptureKit (excludes own PID, no background stream)
  → Smart Post Cleaner (outer margins, sidebars, top banners, Likes/RT rows)
  → CoreGraphics + ImageIO (rounded corners, shadow, framing, Core Image for wallpaper blur)
  → Optional copy and paste + optional atomic save (com.apple.screencapture folder)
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

## Earlier benchmarks (Apple M4 Pro, macOS 27.3, Swift 6.4.4 `-O`)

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

## Tests

Run `swift test` for rendering, clipboard, clip and settings tests. To include the floating preview test on a Mac with an active desktop, run `SHOTSNAP_TEST_PANELS=1 swift test`. The test shows a synthetic image for just over five seconds. It does not take a screenshot or paste into another app.

## Layout

```text
Sources/ShotSnap/   # main, AppDelegate, Config, HotkeyMonitor, OverlayController,
                    # CaptureEngine, ImageStyler, PostCleaner, TextOCR,
                    # PinnedWindow, QuickEditor, SoundAndSave, PreviewToast,
                    # MenuSwitchRow, SettingsWindow, AppearanceEditor,
                    # CaptureDelivery, TemporaryPaste
scripts/            # generate_icon.swift (Retina AppIcon.icns)
assets/demo.gif     # README demo GIF
build.sh            # Build, package & sign ShotSnap.app
```

---

## License

[MIT License](LICENSE) © 2026 dadg-tech.
