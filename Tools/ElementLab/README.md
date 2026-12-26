# ShotSnap Element Lab

A development package for selecting a visible post in an iPhone screenshot of the X timeline. The package is independent of the shipping macOS app.

## ShotSnap X Auto

The standalone Apple Shortcut accepts one image from the share sheet. When launched without input it takes a screenshot. Place a complete post near the middle of the phone display. Quick Look shows the crop and lets you share or save it. If there is no reliable match, Quick Look shows the original.

The shortcut uses built-in actions. It compresses the width of a copy to 240 pixels while retaining every row. A local HTML document contains the JavaScript from `Shortcut/crop.js` and the Base64 image. Shortcuts converts that document to rich text. The script returns just the vertical offset and height, and Crop Image uses the full-resolution source. The embedded document permits data images and inline code and has no external resources. The command needs neither a web server nor ShotSnap Lab.

This relies on JavaScript running during Shortcuts' rich text conversion. Test on each target OS. Screen overlays, a missing separator, image compression, other apps and changes in X's layout can affect detection. Images hidden by a button or off screen cannot be recovered. Use one screenshot at a time.

### ShotSnap X Auto Fast

Fast is a separate shortcut with the same two entry points and Quick Look. It scans a 96-pixel-wide copy at the original height. If a scroll indicator affects the rightmost column, it also checks the line just inside that edge. The final crop always uses the original image. Test additional layouts if changing the width since resampling can alter separator and footer detection.

The builder percent-encodes the static HTML once. At runtime the shortcut inserts just the width and the Base64 preview into a local data URI, saving a second encoding pass and two intermediate actions. Keep other dynamic text out of this template. The image from either branch goes straight to Quick Look.

### ShotSnap X Auto Fast Plus

Fast Plus selects the same post as Fast and extends the crop to the next divider to include replies, reposts, likes and other visible reactions. If the floating navigation bar covers the middle of the divider just below an attachment, the shortcut checks both edges for the same thin line. Without a reliable divider it keeps the Fast crop. Controls covering the counts in the screenshot will also cover them in the result.

### ShotSnap X Auto Fast Plus v2

This separate copy keeps the reaction row. A high-contrast floating bar can place a shadow below the post that Fast Plus mistakes for the bottom of an attachment. If the usual search fails, v2 checks earlier attachment edges for a thin divider visible on both sides of the bar. It can only shorten the fallback crop. The selected post and the 96-pixel preview stay the same.

### Build the shortcuts on macOS

Run the following from this directory. The Python script builds a local, unsigned workflow with no photos. The separate signing step sends the workflow template to Apple for validation. Anyone with the signed file can import it.

```sh
python3 Shortcut/build.py
shortcuts sign --mode anyone --input .build/Shortcuts/template.shortcut --output ".build/Shortcuts/ShotSnap X Auto.shortcut"
open ".build/Shortcuts/ShotSnap X Auto.shortcut"
```

To build the separate Fast copy, use a different output name and leave Auto installed.

```sh
python3 Shortcut/build.py --fast
shortcuts sign --mode anyone --input .build/Shortcuts/fast.shortcut --output ".build/Shortcuts/ShotSnap X Auto Fast.shortcut"
open ".build/Shortcuts/ShotSnap X Auto Fast.shortcut"
```

Use separate names for each version with reactions so they can be compared on the same device. The builder writes unsigned workflows in `.build/Shortcuts/`.

| Build command | Output | Suggested name after signing |
| --- | --- | --- |
| `python3 Shortcut/build.py --fast-plus` | `fast-plus.shortcut` | `ShotSnap X Auto Fast Plus.shortcut` |
| `python3 Shortcut/build.py --fast-plus-v2` | `fast-plus-v2.shortcut` | `ShotSnap X Auto Fast Plus v2.shortcut` |

Run the synthetic light and dark timeline checks with `node Shortcut/test.js` and the workflow wiring checks with `python3 Shortcut/test_workflow.py`. For unattended tests, build each variant with the additional `--batch` flag and sign and import the result under a test name. This omits Quick Look. Run it on a single PNG with `shortcuts run "TEST NAME" --input-path input.png --output-path result.png --output-type public.png`.

## Synthetic benchmarks

Run `python3 Benchmarks/run.py --check` to generate 20 example feeds and compare the JS variants (including both Fast Plus versions) and the Swift library against labelled bounds. The [benchmark guide](Benchmarks/README.md) covers the width sweep, optional batch shortcuts and Markdown and JSON reports. Generated files stay in `.build/`.

## Swift package and Mac test app

`ElementDetection` uses Core Graphics to locate thin dividers, an avatar column, attachment borders and spaced action icons. Vision adds text geometry and counter hints. Coordinates use original pixels, with the origin at the top left. The Swift library has no AppKit dependency. The separate macOS executable uses AppKit and SwiftUI.

Run from this directory with Xcode installed.

```sh
./build.sh
open -a "$PWD/.build/ShotSnap Lab.app" /path/to/screenshots/*.PNG
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release
.build/release/ElementLab --batch .build/results /path/to/screenshots/*.PNG
```

The Mac shortcut «ShotSnap — Снимок элемента» uses Take Screenshot (main display only) followed by Open File in ShotSnap Lab. For a permanent receiver, put the bundled app in your Applications folder. Use the same bundle identifier when rebuilding.

- Click a post or paragraph. Drag to draw an arbitrary crop, including on a desktop screenshot.
- Use ↑ to expand and ↓ to narrow the selection. Use ← and → to browse a group of files.
- Toggle «Контуры» to inspect candidates. Copy with ⌘C or save a PNG with ⌘S.
- Batch mode skips images requiring a manual selection and refuses to overwrite existing files. Its exit code is nonzero if any file was skipped or failed.

Keep personal inputs and generated outputs outside version control. Unit tests use generated images only.
