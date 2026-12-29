# LibRaw 0.22.3 in FramIQ

Source: https://github.com/LibRaw/LibRaw, tag 0.22.3. The folders `src`, `internal` and `libraw` are unchanged.

Added by FramIQ (MIT License): `Package.swift` and the narrow C interface `framiq_libraw.h` / `framiq_libraw.cpp`.

LibRaw is used under the GNU LGPL 2.1 (`LICENSE.LGPL`). It is also available under the CDDL 1.0 (`LICENSE.CDDL`).

## Use your own version

LibRaw is a separate library inside of the app, so you can replace it. Change the source here, then run in this folder:

```bash
swift build -c release
cp .build/release/libLibRaw.dylib /Applications/FramIQ.app/Contents/Frameworks/LibRaw.framework/Versions/A/LibRaw
codesign --force --sign - /Applications/FramIQ.app/Contents/Frameworks/LibRaw.framework
codesign --force --sign - --preserve-metadata=entitlements,flags /Applications/FramIQ.app
```
