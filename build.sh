#!/bin/bash
# 编译、测试并打包 GM550 Audio Studio.app。
#   ./build.sh            测试并打包到 build/
#   ./build.sh install    同上，再装到「应用程序」
#   ./build.sh test       只跑测试
set -euo pipefail
cd "$(dirname "$0")"
action=${1:-build}
[[ $action == build || $action == install || $action == test ]] || { echo "用法：$0 [install|test]"; exit 64; }

prefix=/opt/homebrew
[[ -f "$prefix/lib/libusb-1.0.a" ]] || prefix=/usr/local
[[ -f "$prefix/lib/libusb-1.0.a" ]] || { echo "缺少 libusb，请先执行 brew install libusb"; exit 1; }

name="GM550 Audio Studio"
app="build/$name.app"
work=$(mktemp -d "${TMPDIR:-/tmp}/gm550-build.XXXXXX")
trap 'rm -rf "$work"' EXIT
flags=(-std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror -ISources/Shared -ISources/Audio)
audio=(-framework CoreAudio -framework AudioToolbox -framework Accelerate)
swift=(xcrun swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macos13.0" -module-cache-path "$work/cache")

# 四组测试互不依赖，并行执行
pids=()
(xcrun clang "${flags[@]}" Tests/CoreTest.c -o "$work/core" && "$work/core") & pids+=($!)
(xcrun clang "${flags[@]}" Tests/EngineTest.c "${audio[@]}" -o "$work/engine" && TEST_DIR="$work" "$work/engine") & pids+=($!)
("${swift[@]}" Sources/App/SystemAudio.swift Sources/App/OutputSwitcher.swift Tests/OutputSwitcherTest.swift \
    -o "$work/switcher" && "$work/switcher") & pids+=($!)
(xcrun clang "${flags[@]}" -mmacosx-version-min=13.0 -c Sources/Audio/Bridge.c -o "$work/test-bridge.o" &&
    "${swift[@]}" -import-objc-header Sources/Audio/Bridge.h Sources/App/{Mix,StudioMix,Tuning}.swift Tests/TuningTest.swift \
    "$work/test-bridge.o" "${audio[@]}" -o "$work/tuning" && "$work/tuning") & pids+=($!)
failed=0
for p in "${pids[@]}"; do wait "$p" || failed=1; done
[[ $failed == 0 ]] || { echo "测试未通过"; exit 1; }
[[ $action == test ]] && exit 0

new="$work/app.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources" build
cp -X Resources/Info.plist "$new/Contents/"
cp -X Resources/AppIcon.icns "$new/Contents/Resources/"
xcrun clang "${flags[@]}" -I"$prefix/include" Sources/Sender/Sender.c "$prefix/lib/libusb-1.0.a" \
    -framework IOKit -framework CoreFoundation -framework Security -o "$new/Contents/MacOS/gm550-sender"
xcrun clang "${flags[@]}" -mmacosx-version-min=13.0 -c Sources/Audio/Bridge.c -o "$work/bridge.o"
"${swift[@]}" -import-objc-header Sources/Audio/Bridge.h Sources/App/*.swift Sources/App/Views/*.swift "$work/bridge.o" \
    "${audio[@]}" -framework SwiftUI -framework AVFoundation -framework IOKit -o "$new/Contents/MacOS/GM550Studio"
codesign --force --sign - "$new/Contents/MacOS/gm550-sender"
codesign --force --sign - "$new"
codesign --verify --strict "$new"
rm -rf "$app"
mv "$new" "$app"
echo "已生成 $app"

if [[ $action == install ]]; then
    dest="/Applications/$name.app"
    pgrep -x GM550Studio >/dev/null && { echo "请先退出正在运行的 $name"; exit 1; }
    if [[ -e "$dest" ]]; then
        id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$dest/Contents/Info.plist" 2>/dev/null || true)
        [[ $id == local.gm550.studio ]] || { echo "$dest 不是本项目的应用，未覆盖"; exit 1; }
        rm -rf "$dest"
    fi
    ditto "$app" "$dest"
    echo "已安装到 $dest"
fi
