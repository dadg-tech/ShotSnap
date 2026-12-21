---
id: card
kind: project
title: ShotSnap
projects: [shotsnap]
tags: [macos, swift, screenshots, homebrew]
status: active
summary: "Pure Swift 6 + AppKit macOS screenshot and clip recorder (dadg-tech/ShotSnap), Homebrew cask dadg-tech/tap/shotsnap."
verified_commits:
  shotsnap: de15800
verified_at: "2026-12-21T10:45:00.961Z"
watched_paths:
  shotsnap: [build.sh, Package.swift, .github/workflows/ci.yml]
---

## Ownership & Runtime
- Owner: Gleb (`github.com/dadg-tech/ShotSnap`, macOS 14+ Apple Silicon, zero third-party deps).
- Local build & install: `./build.sh` then `ditto ShotSnap.app /Applications/ShotSnap.app`.
- Signing: `build.sh` auto-signs with Apple Development identity to preserve Screen Recording and Accessibility TCC permissions; public Homebrew releases stay ad-hoc until Developer ID notarization is configured (see `kb://org/adr/ADR-0002-macos-app-signing-and-notarization`).
- Distribution: Homebrew cask `dadg-tech/tap/shotsnap`.
