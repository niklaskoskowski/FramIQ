#!/bin/bash
# Fails if photos, projects, LUTs or credentials were committed by accident.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
forbidden='\.(jpe?g|heic|heif|hif|tiff?|dng|raf|cr[23]|arw|nef|orf|rw2|cube|iq|onnx|sqlite.*|p12|p8|cer|mobileprovision|mlmodel|zip|mp4|mov)$|\.framiq/|(^|/)\.env'
if git ls-files | grep -iE "$forbidden"; then echo "These files must not be in the repository." >&2; exit 1; fi
# Pictures are limited to the app icon and the documentation.
if git ls-files | grep -iE '\.png$' | grep -vE '^(App/Assets\.xcassets|docs)/'; then echo "Unexpected pictures." >&2; exit 1; fi
