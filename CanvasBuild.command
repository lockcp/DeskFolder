#!/bin/zsh -f
set -eu
cd "${0:A:h}"
app="$PWD/DeskFolder 1.0.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.deskcanvas.mac</string>
<key>CFBundleExecutable</key><string>DeskFolder</string>
<key>CFBundleName</key><string>DeskFolder</string>
<key>CFBundleDisplayName</key><string>DeskFolder</string>
<key>CFBundleIconFile</key><string>Canvas.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>34</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>读取你选择或拖入的桌面项目。</string>
<key>NSDocumentsFolderUsageDescription</key><string>访问你选择或拖入的文稿。</string>
<key>NSDownloadsFolderUsageDescription</key><string>访问你选择或拖入的下载项目。</string>
<key>NSNetworkVolumesUsageDescription</key><string>访问你选择的网络文件夹。</string>
<key>NSRemovableVolumesUsageDescription</key><string>访问你选择的外接磁盘文件夹。</string>
</dict></plist>
PLIST
cp Canvas.icns LICENSE "$app/Contents/Resources/"
swiftc -parse-as-library -swift-version 5 -O -module-cache-path /private/tmp/LocalDesktopSwiftCache CanvasMain.swift CanvasFiles.swift CanvasView.swift CanvasActions.swift -o "$app/Contents/MacOS/DeskFolder"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$PWD/DeskFolder-1.0.zip"
