#!/bin/sh
set -e

python_xcframework=".build/EmbeddedPython/Python.xcframework"
utilities="$PROJECT_DIR/$python_xcframework/build/utils.sh"

if [ ! -f "$utilities" ]; then
    echo "missing embedded Python build utilities: $utilities" >&2
    exit 2
fi

# Device builds use the selected Apple Development identity. Simulator builds
# in CI disable Xcode signing, but Python extension frameworks still need an
# ad-hoc signature before dyld can load them.
if [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    EXPANDED_CODE_SIGN_IDENTITY=-
    export EXPANDED_CODE_SIGN_IDENTITY
fi

. "$utilities"
install_python "$python_xcframework"

if find "$CODESIGNING_FOLDER_PATH/python" -name '*.so' -print -quit | grep -q .; then
    echo "raw Python extension remained in the app bundle" >&2
    exit 2
fi
