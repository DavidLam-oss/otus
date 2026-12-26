#!/usr/bin/env bash
set -e

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGO_SRC="${1:-$SOURCE_DIR/assets/AppIcon.png}"
APP_BUNDLE="/Applications/Otus.app"
CONTENTS="$APP_BUNDLE/Contents"
RESOURCES="$CONTENTS/Resources"
MACOS_DIR="$CONTENTS/MacOS"
APP_DIR="$RESOURCES/app"

echo "========================================="
echo " Building Otus.app (Lightweight macOS App)"
echo " Logo: $LOGO_SRC"
echo " Destination: $APP_BUNDLE"
echo "========================================="

# 1. 准备目录结构
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES"
mkdir -p "$APP_DIR"

# 2. 生成多分辨率 AppIcon.icns (裁剪去除外围暗色画布，生成符合 Apple HIG 规范的纯净透明圆角图标)
TMP_DIR_BUILD=$(mktemp -d)
CLEAN_PNG="$TMP_DIR_BUILD/app_icon_clean.png"
TMP_ICONSET="$TMP_DIR_BUILD/icon.iconset"
mkdir -p "$TMP_ICONSET"

echo "[1/4] Generating AppIcon.icns (Apple HIG transparent squircle)..."
if [[ "$LOGO_SRC" == *.png ]] && [[ "$LOGO_SRC" == *"AppIcon.png"* ]]; then
  cp "$LOGO_SRC" "$CLEAN_PNG"
else
  swift "$SOURCE_DIR/native/clean-icon.swift" "$LOGO_SRC" "$CLEAN_PNG"
fi

sips -s format png -z 16 16     "$CLEAN_PNG" --out "$TMP_ICONSET/icon_16x16.png" >/dev/null
sips -s format png -z 32 32     "$CLEAN_PNG" --out "$TMP_ICONSET/icon_16x16@2x.png" >/dev/null
sips -s format png -z 32 32     "$CLEAN_PNG" --out "$TMP_ICONSET/icon_32x32.png" >/dev/null
sips -s format png -z 64 64     "$CLEAN_PNG" --out "$TMP_ICONSET/icon_32x32@2x.png" >/dev/null
sips -s format png -z 128 128   "$CLEAN_PNG" --out "$TMP_ICONSET/icon_128x128.png" >/dev/null
sips -s format png -z 256 256   "$CLEAN_PNG" --out "$TMP_ICONSET/icon_128x128@2x.png" >/dev/null
sips -s format png -z 256 256   "$CLEAN_PNG" --out "$TMP_ICONSET/icon_256x256.png" >/dev/null
sips -s format png -z 512 512   "$CLEAN_PNG" --out "$TMP_ICONSET/icon_256x256@2x.png" >/dev/null
sips -s format png -z 512 512   "$CLEAN_PNG" --out "$TMP_ICONSET/icon_512x512.png" >/dev/null
sips -s format png -z 1024 1024 "$CLEAN_PNG" --out "$TMP_ICONSET/icon_512x512@2x.png" >/dev/null

iconutil -c icns "$TMP_ICONSET" -o "$RESOURCES/AppIcon.icns"
cp "$CLEAN_PNG" "$SOURCE_DIR/assets/AppIcon.png"
rm -rf "$TMP_DIR_BUILD"

# 3. 生成 Info.plist (指定 LSUIElement=true，纯静默后台，不占 Dock)
echo "[2/4] Writing Info.plist..."
cat << 'EOF' > "$CONTENTS/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.davidlin.otus</string>
    <key>CFBundleName</key>
    <string>Otus</string>
    <key>CFBundleDisplayName</key>
    <string>Otus</string>
    <key>CFBundleExecutable</key>
    <string>Otus</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Otus captures local compressed screenshots for generating your personal developer journal.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Otus reads active browser URLs and window titles for journaling.</string>
</dict>
</plist>
EOF

# 4. 同步应用源码与二进制
echo "[3/4] Packaging application files..."
rsync -a --exclude ".*" --exclude "docs" --exclude "archive" \
  --exclude "node_modules" --exclude "*.md" \
  "$SOURCE_DIR/" "$APP_DIR/"

# 预编译所有 Swift 原生组件
mkdir -p "$APP_DIR/bin"
swiftc -O "$SOURCE_DIR/native/ocr.swift" -o "$APP_DIR/bin/otus-ocr"
swiftc -O "$SOURCE_DIR/native/input-monitor.swift" -o "$APP_DIR/bin/otus-input-monitor"
swiftc -O "$SOURCE_DIR/native/browser-tab.swift" -o "$APP_DIR/bin/otus-browser-tab"
swiftc -O "$SOURCE_DIR/native/img-diff.swift" -o "$APP_DIR/bin/otus-diff"
swiftc -O "$SOURCE_DIR/native/perms-check.swift" -o "$APP_DIR/bin/otus-perms"
swiftc -O "$SOURCE_DIR/native/menu-bar.swift" -o "$APP_DIR/bin/otus-menu-bar"
swiftc -O "$SOURCE_DIR/native/display-focus.swift" -o "$APP_DIR/bin/otus-display-focus"
swiftc -O "$SOURCE_DIR/native/redact-image.swift" -o "$APP_DIR/bin/otus-redact-image"

# window-title 不能只是裸二进制：AX（辅助功能）权限在 macOS 上绑定 bundle 身份，
# 裸命令行二进制拿不到稳定的 AX 授权，AppleSystemPolicy 甚至会直接 SIGKILL。
# 因此要把 Swift 源码编译进一个带 Info.plist 的最小 .app，并对整个 bundle 做 adhoc 签名。
# 之前这里漏了这一步，从 dmg 安装后会退化成运行时首次触发再源码重编（且用户若没装
# Command Line Tools，那一步会直接失败）。
WT_APP="$APP_DIR/bin/OtusWindowTitle.app"
WT_MACOS="$WT_APP/Contents/MacOS"
mkdir -p "$WT_MACOS"
swiftc -O "$SOURCE_DIR/native/window-title.swift" -o "$WT_MACOS/OtusWindowTitle"
cat > "$WT_APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OtusWindowTitle</string>
    <key>CFBundleIdentifier</key><string>com.davidlin.otus.window-title</string>
    <key>CFBundleName</key><string>OtusWindowTitle</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSBackgroundOnly</key><true/>
    <key>LSUIElement</key><true/>
    <key>NSSupportsAutomaticTermination</key><true/>
    <key>NSSupportsSuddenTermination</key><true/>
</dict>
</plist>
PLIST
# 清掉 com.apple.provenance 扩展属性，否则 AppleSystemPolicy 会在内核层直接 SIGKILL
xattr -cr "$WT_APP" 2>/dev/null || true
codesign --force --deep -s - "$WT_APP" 2>/dev/null || true

# Phase 2b：构建统一原生感知与捕获守护进程 OtusAgent.app（ScreenCaptureKit + 硬件 HEIC + AX + 内存 OCR）
AGENT_APP="$APP_DIR/bin/OtusAgent.app"
AGENT_MACOS="$AGENT_APP/Contents/MacOS"
mkdir -p "$AGENT_MACOS"
swiftc -O "$SOURCE_DIR/native/otus-agent.swift" -o "$AGENT_MACOS/OtusAgent"
cat > "$AGENT_APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OtusAgent</string>
    <key>CFBundleIdentifier</key><string>com.davidlin.otus.agent</string>
    <key>CFBundleName</key><string>OtusAgent</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>2.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSBackgroundOnly</key><true/>
    <key>LSUIElement</key><true/>
    <key>NSScreenCaptureUsageDescription</key><string>OtusAgent captures full-screen local snapshots for your personal developer journal.</string>
    <key>NSAccessibilityUsageDescription</key><string>OtusAgent reads focused window titles, document paths, and window bounds for journaling.</string>
    <key>NSAppleEventsUsageDescription</key><string>OtusAgent reads active browser URLs and tab titles for journaling.</string>
</dict>
</plist>
PLIST
# 优先使用环境变量指定的证书；未指定时自动探测本机 "Otus Local Dev"，不存在则回退 ad-hoc (-)
if [[ -n "${OTUS_CODESIGN_IDENTITY:-}" ]]; then
  CODESIGN_ID="$OTUS_CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"Otus Local Dev"'; then
  CODESIGN_ID="Otus Local Dev"
else
  CODESIGN_ID="-"
fi
echo " Code Signing: $CODESIGN_ID"
xattr -cr "$AGENT_APP" 2>/dev/null || true
codesign --force --deep -s "$CODESIGN_ID" "$AGENT_APP" 2>/dev/null || true

# 其余裸二进制同样需要清 provenance + adhoc 重签名，否则部分文件上会偶发
# "load code signature error 2" 直接被系统杀掉。
for b in otus-ocr otus-input-monitor otus-browser-tab otus-diff otus-perms otus-menu-bar otus-display-focus otus-redact-image; do
  xattr -c "$APP_DIR/bin/$b" 2>/dev/null || true
  codesign --force -s - "$APP_DIR/bin/$b" 2>/dev/null || true
done

# 5. 写入启动二进制
echo "[4/4] Creating launcher binary..."
cat << 'EOF' > "$MACOS_DIR/Otus"
#!/usr/bin/env bash
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../Resources/app" && pwd)"
export PATH="/usr/local/bin:/opt/homebrew/bin:$PATH"

if [ $# -eq 0 ]; then
  exec "$DIR/bin/otus" open-latest
else
  exec "$DIR/bin/otus" "$@"
fi
EOF
chmod +x "$MACOS_DIR/Otus"
chmod +x "$APP_DIR/bin/otus"
chmod +x "$APP_DIR/bin/"*

# 6. 代码签名 (使用与 OtusAgent.app 一致的固定身份，避免 --deep 覆盖回 ad-hoc)
echo "[5/5] Applying code signature ($CODESIGN_ID)..."
codesign --force --deep -s "$CODESIGN_ID" "$APP_BUNDLE" 2>/dev/null || true

echo "========================================="
echo " Otus.app successfully created!"
echo " Path: $APP_BUNDLE"
echo " Bundle ID: com.davidlin.otus"
echo "========================================="
