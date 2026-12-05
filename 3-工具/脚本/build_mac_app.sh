#!/bin/zsh
# 在 Apple 芯片的 Mac 上构建「视频剪辑 SOP.app」。
# 用法（仓库根目录）:
#   zsh 3-工具/脚本/build_mac_app.sh
# 产物: dist/视频剪辑SOP.app
# 这个应用不进 Git。里面的 project-root 是你这台电脑上的项目路径。
set -eu
setopt pipefail

cd "$(dirname "$0")/../.."
ROOT="$(pwd -P)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "【需要 Mac】视频剪辑 SOP 应用只能在 Apple 芯片的 Mac 上构建。"
  echo "当前系统不是 macOS。请把本仓库放到那台 Mac 上，安装 Xcode 命令行工具后重新运行："
  echo "  xcode-select --install"
  echo "  zsh 3-工具/脚本/build_mac_app.sh"
  echo "产物在 dist/视频剪辑SOP.app。仓库不附带已编译的应用。"
  exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "【需要 Apple 芯片】当前架构是 $(uname -m)。这套 SOP 和应用只支持 Apple 芯片 Mac。"
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1 && ! command -v xcrun >/dev/null 2>&1; then
  echo "【需要命令行工具】找不到 swiftc。请先运行 xcode-select --install，装完再执行本脚本。"
  exit 1
fi

APP="$ROOT/dist/视频剪辑SOP.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/macos/Info.plist" "$APP/Contents/Info.plist"
printf '%s\n' "$ROOT" > "$APP/Contents/Resources/project-root"

icon_ok=0
if python3 "$ROOT/macos/make_icon.py" && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  ICONDIR="$(mktemp -d)"
  ICONSET="$ICONDIR/AppIcon.iconset"
  mkdir -p "$ICONSET"
  SRC="$ROOT/macos/AppIcon.png"
  if sips -z 16 16 "$SRC" --out "$ICONSET/icon_16x16.png" >/dev/null &&
    sips -z 32 32 "$SRC" --out "$ICONSET/icon_16x16@2x.png" >/dev/null &&
    sips -z 32 32 "$SRC" --out "$ICONSET/icon_32x32.png" >/dev/null &&
    sips -z 64 64 "$SRC" --out "$ICONSET/icon_32x32@2x.png" >/dev/null &&
    sips -z 128 128 "$SRC" --out "$ICONSET/icon_128x128.png" >/dev/null &&
    sips -z 256 256 "$SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null &&
    sips -z 256 256 "$SRC" --out "$ICONSET/icon_256x256.png" >/dev/null &&
    sips -z 512 512 "$SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null &&
    sips -z 512 512 "$SRC" --out "$ICONSET/icon_512x512.png" >/dev/null &&
    sips -z 1024 1024 "$SRC" --out "$ICONSET/icon_512x512@2x.png" >/dev/null &&
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    icon_ok=1
  fi
  rm -rf "$ICONDIR"
fi
if [[ "$icon_ok" != 1 ]]; then
  echo "【提示】没有生成图标，应用仍可使用，只是图标是系统默认的。"
fi

if command -v xcrun >/dev/null 2>&1; then
  xcrun --sdk macosx swiftc -target arm64-apple-macosx12.0 -O -whole-module-optimization -framework Cocoa -framework WebKit -o "$APP/Contents/MacOS/Workbench" "$ROOT/macos/WorkbenchApp/main.swift"
else
  swiftc -target arm64-apple-macosx12.0 -O -whole-module-optimization -framework Cocoa -framework WebKit -o "$APP/Contents/MacOS/Workbench" "$ROOT/macos/WorkbenchApp/main.swift"
fi
chmod 755 "$APP/Contents/MacOS/Workbench"

if command -v lipo >/dev/null 2>&1; then
  lipo "$APP/Contents/MacOS/Workbench" -verify_arch arm64
fi

if codesign --force --sign - --identifier "com.daijiaobu.video-clip-sop.workbench" "$APP"; then
  echo "已做本机临时签名（ad-hoc），没有向 Apple 公证。"
else
  echo "【提示】临时签名没做成。本机仍可在访达里右键该应用，选择「打开」。"
fi

echo "【完成】已构建: $APP"
echo "双击这个应用，或在终端执行: open \"$APP\""
echo "也可以把它拖到「应用程序」或 Dock。它打开的是构建时的这一份项目。"
echo "窗口里是现有工作台，只连接 127.0.0.1。关掉窗口会停止本应用自己启动的服务。"
echo "若系统提示无法打开：在访达中右键该应用 → 打开。此应用未做 Apple 公证。"
