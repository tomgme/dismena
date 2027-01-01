#!/bin/bash
# Buduje dismena.app do katalogu wyjsciowego. Podpis: zmienna DISMENA_SIGN (nazwa certyfikatu), brak = ad-hoc.
# Ad-hoc zmienia tozsamosc przy kazdym buildzie, wiec macOS gubi zgode Dostepnosc; podpisuj wlasnym certyfikatem (DISMENA_SIGN).
# Uzycie: build/make-app.sh [katalog-wyjsciowy]   (domyslnie build/out)
# Istniejacy dismena.app nie jest kasowany: trafia do dismena.app.old-<czas>.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build/out}"
VERSION="0.10.0"
cd "$ROOT"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
[ -x "$BIN/DismenaApp" ] && [ -x "$BIN/dismena" ] || { echo "STOP: brak binarek w $BIN"; exit 1; }
APP="$OUT/dismena.app"
mkdir -p "$OUT"
[ -e "$APP" ] && mv "$APP" "$APP.old-$(date +%s)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/assets/dismena.icns" "$ROOT/assets/LogoGmerekIT.png" "$APP/Contents/Resources/"
cp -R "$ROOT/changelog" "$APP/Contents/Resources/changelog"
"$ROOT/build/i18n.py" lproj "$APP/Contents/Resources"
cp "$BIN/DismenaApp" "$APP/Contents/MacOS/DismenaApp"
cp "$BIN/dismena" "$APP/Contents/MacOS/dismena"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>at.gmerek.dismena</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>de</string><string>pl</string></array>
<key>CFBundleName</key><string>dismena</string>
<key>CFBundleDisplayName</key><string>dismena</string>
<key>CFBundleExecutable</key><string>DismenaApp</string>
<key>CFBundleIconFile</key><string>dismena</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 Tomasz Gmerek</string>
</dict></plist>
PLIST
# Najpierw CLI, potem całość. Z certyfikatem: hardened runtime i znacznik czasu (wymagane do notaryzacji).
OPTS=(); [ -n "${DISMENA_SIGN:-}" ] && OPTS=(--options runtime --timestamp)
# DISMENA_KEYCHAIN = osobny pęk podpisu, wtedy certyfikat tylko z niego.
[ -n "${DISMENA_KEYCHAIN:-}" ] && OPTS+=(--keychain "$DISMENA_KEYCHAIN")
codesign --force ${OPTS[@]+"${OPTS[@]}"} -i at.gmerek.dismena.cli -s "${DISMENA_SIGN:--}" "$APP/Contents/MacOS/dismena"
codesign --force ${OPTS[@]+"${OPTS[@]}"} -s "${DISMENA_SIGN:--}" "$APP"
codesign --verify --deep --strict "$APP"
echo "OK: $APP"
