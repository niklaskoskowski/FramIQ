# Lensfun 0.3.4 in FramIQ

Source: https://github.com/lensfun/lensfun, tag v0.3.4. The `.cpp` files, `lensfunprv.h` and `windows/mathconstants.h` are
unchanged. `lensfun/lensfun.h` is Lensfun's `lensfun.h.in` with the version numbers filled in.

Added by FramIQ (MIT License): `Package.swift`, `lensfun/config.h`, the narrow C interface `framiq_lensfun.h` /
`framiq_lensfun.cpp` and `glib`, a small replacement for the few GLib functions Lensfun needs.

Lensfun is used under the GNU LGPL 3 (`lgpl-3.0.txt`, which builds on `gpl-3.0.txt`).
The lens database in `Sources/LensKit/Database` is licensed under CC BY-SA 3.0 (`cc-by-sa-3.0.txt`) and unchanged.

## Use your own version

Lensfun is a separate library inside of the app, so you can replace it. Change the source here, then run in this folder:

```bash
swift build -c release
cp .build/release/libLensfun.dylib /Applications/FramIQ.app/Contents/Frameworks/Lensfun.framework/Versions/A/Lensfun
codesign --force --sign - /Applications/FramIQ.app/Contents/Frameworks/Lensfun.framework
codesign --force --sign - --preserve-metadata=entitlements,flags /Applications/FramIQ.app
```
