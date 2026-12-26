# Feed benchmarks

Run from `Tools/ElementLab` on macOS with Xcode 26+, Python 3.9+ and Node 20+.

```sh
python3 Benchmarks/run.py --check
```

This builds the release helper, draws the test feeds and runs the Swift and JS detectors locally. No installed shortcuts, signing, photos, simulator, server or third-party packages are needed. The runner prints a new directory under `.build/benchmarks/` on each invocation. It contains the following local files.

- `examples.png` shows three scaled screenshots side by side.
- The full-resolution PNGs and `fixtures.json` contain the synthetic inputs and their expected crops.
- `report.md` summarizes timings, accuracy and individual failures. `report.json` retains the samples and actual coordinates.
- Optional CLI runs also keep the PNGs returned by Shortcuts. The raw preview buffers are temporary.

Only the generator, benchmarks and tests belong in Git. Use the same OS, hardware, power mode and software versions for comparisons. The layout and illustration seed are fixed, but system fonts, SF Symbols and resampling may vary across macOS versions.

## Inputs and scoring

Each scene runs in light and dark appearance. The three pixel sizes are 1179 × 2556, 1206 × 2622 and 1290 × 2796. Expected vertical ranges are specified by the renderer in original image pixels, top inclusive and bottom exclusive. The crop spans the entire width. The clean target ends 34 design points above the next divider. Both Fast Plus versions use the divider itself. A missing target means the shortcut should return the unchanged input.

| Group | Scene | What it tests |
| --- | --- | --- |
| Core | photo | A post containing an illustrated lake |
| Core | quote | A nested post and poster |
| Core | short | Two lines between adjacent posts with media |
| Core | long | Multiple paragraphs without media |
| Core | empty | No post |
| Core | partial | Incomplete attachment without a bottom divider |
| Stress | scroll | Scroll indicator covers the right end of the upper rule |
| Stress | navigation | A subtle floating bar covers the centre of the lower rule |
| Stress | indicator | Higher contrast navigation, shadow and home indicator |
| Stress | horizon | An unfinished illustration contains a sharp horizontal boundary |

`--check` fails when a core edge differs by more than two pixels, a positive core case is missed, a negative core case is cropped, or any CLI output has altered pixels. For Fast Plus v2 it also checks every complete post in the stress group, including both indicator scenes. `--strict` enforces all cases for every variant. Both groups always contribute to the summary. Running without either flag reports differences without failing. Execution errors and inconsistent outputs across repeats always fail.

- Found counts any returned crop on a positive case, including wrong bounds. Exact and ±2 px each require both edges to match. FP counts cropped negatives. Mean absolute edge errors use detected positives only.
- Median and nearest-rank P95 pool timed calls across the measured images. Each detector gets one untimed warm-up per image and configuration. The speedup is the ratio of median times to Auto within the same execution environment.
- JS measures the production `card` function in Node at widths 240 (Auto), 192, 144, 120, 96 (Fast, Fast Plus and Fast Plus v2), 80, 64 and 48. Core Graphics resizes the columns only. The report estimates the Base64 payload from the PNG size, excluding the HTML and any second encoding. JS timings exclude resizing, encoding, WebKit and cropping.
- Swift measures detection and default selection on the full image. Use `--ocr` to include Vision. Missing Vision results due to a service error stop the run.
- CLI measures from launching `shortcuts run` to return of the output PNG. It includes Shortcuts, resizing, encoding, rendering and I/O. PNG validation runs afterwards. Each result must match a contiguous, row-aligned slice of the original after decoding to sRGB RGBA. Full-size identical output counts as no crop. CLI results exclude screenshot capture and Quick Look.

## Further checks

```sh
python3 Benchmarks/test_report.py
python3 Benchmarks/run.py --iterations 10 --only photo-light quote-dark empty-dark
python3 Benchmarks/run.py --ocr --iterations 3
python3 Benchmarks/run.py --strict --skip-build
```

`--only` filters the reported cases and the CLI and JS inputs. The Swift helper always renders the full gallery. Use `--skip-build` only after building the current release helper.

## Optional Shortcuts measurements

Use dedicated, installed copies generated with `--batch` as described in the [lab instructions](../README.md). A normal interactive shortcut can wait indefinitely for Quick Look. The runner never creates, imports, signs or replaces shortcuts. It invokes only the named workflows with synthetic PNGs. Choose trusted local copies and pass their actual names.

```sh
python3 Benchmarks/run.py --runs 3 --check \
  --shortcut auto 'Auto Batch' --shortcut fast 'Fast Batch' \
  --shortcut plus 'Fast Plus Batch' --shortcut plus-v2 'Fast Plus v2 Batch'
```

Each shortcut gets one warm-up. The runner reverses their order on alternating images and repeats. Each call has a 120-second timeout. Default settings use five measured detector calls and one measured CLI call per input. Device performance must be measured separately.

## Interpreting failures

On macOS 27.3 the default core checks passed. The stress cases exposed several limitations. The scroll thumb can join adjacent posts at wider preview widths. A high-contrast navigation bar can extend the crop below the post. A sharp horizon inside a partial image can be mistaken for an attachment border. See the per-case coordinates in the report before changing the thresholds.

With `--ocr --check`, the Swift library selected the central paragraph on both empty screens. The lab supports paragraph selection, but this benchmark requires the original image when no complete post is available. The check therefore failed on those two inputs. Swift results include the selected kind and horizontal range to help diagnose this case.

## Fast Plus comparison

On the 20 synthetic screens, the JS implementation of Fast Plus v2 matched all 14 complete posts exactly. Fast Plus matched 12. Only the two indicator crops changed. Both start at row 796 and end just before row 2397 in v2. Fast Plus included 192 extra rows in light mode and 191 in dark mode. Both versions still cropped the two incomplete horizon scenes out of six negative cases.

## Earlier macOS reference

In a separate paired test on 17 real feed screenshots, the batch Auto and Fast shortcuts returned 17 byte-identical pairs. Median time was 8.45 s for Auto and 2.02 s for Fast (4.19× speedup). One warm-up per variant preceded one timed call per image with alternating order. That dataset stays private. This historical result is neither a threshold for synthetic inputs nor an iPhone measurement.
