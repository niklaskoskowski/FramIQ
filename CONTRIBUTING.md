# Contributing

Issues and pull requests are welcome, in German or English.

## Setup

You need an Apple silicon Mac with macOS 26 or later and Xcode 27.

```bash
swift test
```

`framiqctl demo <folder>` writes an artificial test shoot with bursts, a bracket, RAW files and a broken file, so you
can try everything without real photos.

The Xcode project is generated from `project.yml`. After adding files to `App/`, run `xcodegen`.

## Rules

- **No photos of people, RAWs, project files, LUTs you bought, or credentials.** `Scripts/check-repo.sh` runs in CI.
- No code from GPL or AGPL projects.
- New libraries need a fixed version and an entry in `THIRD_PARTY.md`.
- Raise `PhotoAnalyzer.version` or `ContentReader.version` when a measurement changes. Existing projects then recompute that step.
- The interface uses standard SwiftUI components and German text.
