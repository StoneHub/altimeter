#!/bin/zsh
# Build the app from the Swift package (no Xcode project needed).
#
#   Scripts/build.sh           build  → build/Altimeter.app
#   Scripts/build.sh install   build, copy to ~/Applications, link `altimeter` into ~/.local/bin
#   Scripts/build.sh demo      build and open with sample tasks, apart from your own list
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="Altimeter"
BUNDLE="build/$NAME.app"
OWNER_DEV_IDENTITY="Apple Development: monroes.awesome@gmail.com (Y33U865KBQ)"

resolve_sign_identity() {
  if [[ -n "${ALTIMETER_SIGN_IDENTITY:-}" ]]; then
    echo "$ALTIMETER_SIGN_IDENTITY"
    return
  fi
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$OWNER_DEV_IDENTITY"; then
    echo "$OWNER_DEV_IDENTITY"
    return
  fi
  echo "-"
}

sign_item() {
  local identity="$1"
  local target="$2"
  if [[ "$identity" == Developer\ ID\ Application:* ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$target"
  else
    codesign --force --sign "$identity" "$target"
  fi
}

build() {
  swift build -c release
  mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources" build/AppIcon.iconset
  if [[ ! -f build/AppIcon.icns || Scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
    swift Scripts/make-icon.swift build/AppIcon.png
    for s in 16 32 128 256 512; do
      sips -z $s $s build/AppIcon.png --out "build/AppIcon.iconset/icon_${s}x$s.png" >/dev/null
      sips -z $((s * 2)) $((s * 2)) build/AppIcon.png --out "build/AppIcon.iconset/icon_${s}x$s@2x.png" >/dev/null
    done
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
  fi
  BIN_DIR="$(swift build -c release --show-bin-path)"
  cp "$BIN_DIR/Altimeter" "$BUNDLE/Contents/MacOS/"
  cp "$BIN_DIR/AltimeterFM" "$BUNDLE/Contents/MacOS/"
  cp Resources/Info.plist "$BUNDLE/Contents/"
  cp build/AppIcon.icns Resources/skydive-rules.txt "$BUNDLE/Contents/Resources/"
  cp altimeter "$BUNDLE/Contents/Resources/altimeter"
  chmod +x "$BUNDLE/Contents/Resources/altimeter"
  SIGN_IDENTITY="$(resolve_sign_identity)"
  sign_item "$SIGN_IDENTITY" "$BUNDLE/Contents/MacOS/AltimeterFM"
  sign_item "$SIGN_IDENTITY" "$BUNDLE"
  echo "built $BUNDLE (signed: $SIGN_IDENTITY)"
}

case "${1:-build}" in
  build) build ;;
  install)
    build
    mkdir -p ~/Applications ~/.local/bin
    ditto "$BUNDLE" ~/Applications/"$NAME.app"
    ln -sf "$PWD/altimeter" ~/.local/bin/altimeter
    ln -sf ~/Applications/"$NAME.app/Contents/MacOS/AltimeterFM" ~/.local/bin/altimeter-fm
    echo "installed ~/Applications/$NAME.app, ~/.local/bin/altimeter, and ~/.local/bin/altimeter-fm. Run: altimeter start" ;;
  demo)
    build
    python3 Samples/sample.py build/demo
    open -n "$BUNDLE" --args "$PWD/build/demo" ;;
  *) echo "usage: $0 [build|install|demo]" >&2; exit 2 ;;
esac
