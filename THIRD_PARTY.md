# Third-party software

FramIQ itself is MIT licensed. It builds on the work below. This list only contains what is in the app today.

| Project | Used for | License |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) 7.12.1 | SQLite project database | MIT |
| [Hummingbird](https://github.com/hummingbird-project/hummingbird) 2.30.0 | Web server for phone and client galleries | Apache 2.0 |
| [SwiftNIO](https://github.com/apple/swift-nio) 2.106.1 and further Swift packages used by Hummingbird | Network connections | Apache 2.0 |
| [LibRaw](https://github.com/LibRaw/LibRaw) 0.22.3 | RAW files macOS cannot open | LGPL 2.1 (or CDDL 1.0) |
| [Lensfun](https://github.com/lensfun/lensfun) 0.3.4 | Lens correction | LGPL 3 |
| [Lensfun database](https://github.com/lensfun/lensfun) 0.3.4 | Measured lenses | CC BY-SA 3.0 |
| [SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) (OpenCV Zoo, 2021dec) | Recognizing the same person | Apache 2.0 |
| [LaMa](https://github.com/advimman/lama), [Core ML version](https://huggingface.co/mlboydaisuke/LaMa-CoreML) | Imagining what is behind removed objects | Apache 2.0 |
| [Sky-Segmentation-and-Post-processing](https://github.com/xiongzhu666/Sky-Segmentation-and-Post-processing), [Core ML version](https://huggingface.co/twistlabs/fotometis-sky) | Finding the sky | MIT |
| [Facet](https://github.com/ncoevoet/facet) | Ideas, start values for grouping, score weights and genre profiles | MIT |

Face, aesthetics, similarity and saliency models are part of macOS (Apple Vision). RAW files are developed by Apple's
Core Image, and by LibRaw if macOS does not know the camera. No model weights are shipped.
LaMa and the sky model are downloaded from Hugging Face when a user asks for them, in a fixed version checked against SHA-256.
SFace is downloaded from OpenCV once, when a user turns on people, and checked against a fixed SHA-256.

The S-Log3/S-Gamut3.Cine and F-Log2 curves follow the formulas published by Sony and Fujifilm.

## GRDB.swift

Copyright (C) 2015-2025 Gwendal Roué

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Facet

Copyright (c) 2026 Nicolas Coevoet (https://github.com/ncoevoet/facet)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Hummingbird, SwiftNIO and related packages

All are licensed under the Apache License 2.0. The full list, the license text and all notices are in
[ThirdPartyNotices.txt](App/ThirdPartyNotices.txt), which is also part of the app.

## LibRaw

Copyright (C) 2008-2025 LibRaw LLC (http://www.libraw.org, info@libraw.org), with code by Dave Coffin, Jacek Gozdz,
Roland Karlsson and Adobe Systems Incorporated; see [COPYRIGHT](Libraries/LibRaw/COPYRIGHT). FramIQ uses it under the
[LGPL 2.1](Libraries/LibRaw/LICENSE.LGPL). The source and how to replace it: [Libraries/LibRaw](Libraries/LibRaw/README.md).

## Lensfun

Copyright (C) 2007 Andrew Zabolotny and the Lensfun contributors. FramIQ uses it under the
[LGPL 3](Libraries/Lensfun/lgpl-3.0.txt). The source and how to replace it: [Libraries/Lensfun](Libraries/Lensfun/README.md).
The lens database is by the Lensfun contributors, unchanged and licensed under
[CC BY-SA 3.0](Libraries/Lensfun/cc-by-sa-3.0.txt).

## SFace

Copyright OpenCV and the SFace authors (Yaoyao Zhong and others). Licensed under the
[Apache License 2.0](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/LICENSE).
FramIQ uses the file unchanged.
