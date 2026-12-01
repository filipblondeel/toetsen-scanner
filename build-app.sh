#!/bin/zsh
# Builds "Toetsen scanner.app" next to this script.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="Toetsen scanner.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/ToetsenScanner" "$APP/Contents/MacOS/ToetsenScanner"
# App icon (regenerate with: swift Tools/make-icon.swift Resources/icon-1024.png, then rebuild the .icns)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Dutch app: macOS then also shows its own texts (Undo menu, panels, buttons) in Dutch.
mkdir -p "$APP/Contents/Resources/nl.lproj"
printf '"CFBundleName" = "Toetsen scanner";\n"CFBundleDisplayName" = "Toetsen scanner";\n' > "$APP/Contents/Resources/nl.lproj/InfoPlist.strings"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Toetsen scanner</string>
  <key>CFBundleDisplayName</key><string>Toetsen scanner</string>
  <key>CFBundleDevelopmentRegion</key><string>nl</string>
  <key>CFBundleLocalizations</key><array><string>nl</string></array>
  <key>CFBundleAllowMixedLocalizations</key><false/>
  <key>CFBundleIdentifier</key><string>local.toetsenscanner</string>
  <key>CFBundleExecutable</key><string>ToetsenScanner</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.education</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
# Copied files can carry Finder metadata, which codesign rejects.
xattr -cr "$APP"
codesign --force --sign - "$APP" >/dev/null
echo "Built $(pwd)/$APP"
