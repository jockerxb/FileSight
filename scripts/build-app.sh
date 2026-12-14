#!/bin/zsh
set -eu
cd "${0:A:h:h}"
version=$(<VERSION)
build_number=$(<BUILD_NUMBER)
if [[ ! "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' || ! "$build_number" =~ '^[1-9][0-9]*$' ]]; then
    print -u2 'VERSION 或 BUILD_NUMBER 格式无效。'
    exit 1
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
swift build --disable-sandbox --cache-path .build/cache -c release --product QianLiYan
swift build --disable-sandbox --cache-path .build/cache -c release --product ScanWorker
swift build --disable-sandbox --cache-path .build/cache -c release --product ReleaseCheck
mkdir -p "$PWD/dist"
staging=$(mktemp -d "$PWD/.build/filesight-package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/千里眼.app"
signature=(--sign -)
case "${1:---preview}" in
    --preview) ;;
    --sign-for-distribution)
        identity=${FILESIGHT_SIGN_IDENTITY:-}
        if [[ "$identity" != 'Developer ID Application:'* ]]; then
            print -u2 '需要有效的 Developer ID Application 签名身份。'
            exit 1
        fi
        signature=(--sign "$identity" --options runtime --timestamp)
        ;;
    *) print -u2 '用法：build-app.sh [--preview|--sign-for-distribution]'; exit 1 ;;
esac
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
icon_developer_dir=${DEVELOPER_DIR:-$(xcode-select -p)}
if [[ -z "${DEVELOPER_DIR:-}" && ! -x "$icon_developer_dir/usr/bin/actool" &&
      -x /Applications/Xcode.app/Contents/Developer/usr/bin/actool ]]; then
    icon_developer_dir=/Applications/Xcode.app/Contents/Developer
fi
icon_name_key=''
if [[ -x "$icon_developer_dir/usr/bin/actool" ]]; then
    icon_sdk=$(DEVELOPER_DIR="$icon_developer_dir" xcrun --sdk macosx --show-sdk-version)
    if (( ${icon_sdk%%.*} >= 26 )); then
        mkdir -p "$staging/layered-icon"
        DEVELOPER_DIR="$icon_developer_dir" xcrun --sdk macosx actool \
            --compile "$staging/layered-icon" --platform macosx --minimum-deployment-target 13.0 \
            --app-icon QianLiYan --output-partial-info-plist "$staging/icon.plist" "$PWD/assets/branding/QianLiYan.icon"
        [[ "$(plutil -extract CFBundleIconName raw "$staging/icon.plist")" == QianLiYan ]]
        cp "$staging/layered-icon/Assets.car" "$app/Contents/Resources/Assets.car"
        icon_name_key='<key>CFBundleIconName</key><string>QianLiYan</string>'
    fi
fi
if [[ -z "$icon_name_key" ]]; then
    print -u2 '未找到支持分层图标的 Xcode，当前构建使用兼容图标。'
fi
iconset="$staging/QianLiYan.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" assets/branding/qianliyan-app-icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" assets/branding/qianliyan-app-icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
icon="$app/Contents/Resources/QianLiYan.icns"
if ! iconutil -c icns "$iconset" -o "$icon"; then
    # CommandLineTools-only installations can contain an iconutil binary that
    # cannot encode iconsets. Reuse only a previously verified app icon; a
    # clean release machine without one must install the full matching Xcode.
    previous_icon="$PWD/dist/千里眼.app/Contents/Resources/QianLiYan.icns"
    if [[ -s "$previous_icon" ]] && file "$previous_icon" | grep -q 'Mac OS X icon'; then
        cp "$previous_icon" "$icon"
        print -u2 '当前 iconutil 不可用，已复用上一个通过验证的应用图标。'
    else
        print -u2 '无法生成应用图标：请安装与 macOS 匹配的完整 Xcode。'
        exit 1
    fi
fi
cp .build/release/QianLiYan "$app/Contents/MacOS/QianLiYan"
cp .build/release/ScanWorker "$app/Contents/MacOS/ScanWorker"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>QianLiYan</string>
<key>CFBundleIdentifier</key><string>local.qianliyan.search</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
<key>CFBundleName</key><string>千里眼</string>
<key>CFBundleDisplayName</key><string>千里眼</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>QianLiYan.icns</string>
$icon_name_key
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
service="$app/Contents/XPCServices/ReleaseCheck.xpc"
mkdir -p "$service/Contents/MacOS"
cp .build/release/ReleaseCheck "$service/Contents/MacOS/ReleaseCheck"
app_id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
cat > "$service/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ReleaseCheck</string>
<key>CFBundleIdentifier</key><string>$app_id.ReleaseCheck</string>
<key>CFBundleName</key><string>ReleaseCheck</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>
</dict></plist>
PLIST
codesign --force "${signature[@]}" --entitlements Security/ReleaseCheck.entitlements "$service"
codesign --force "${signature[@]}" --entitlements Security/Worker.entitlements "$app/Contents/MacOS/ScanWorker"
codesign --force "${signature[@]}" --entitlements Security/App.entitlements "$app"
python3 scripts/verify-entitlements.py "$app"
archive="$staging/FileSight.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
if [[ -e "$PWD/dist/千里眼.app" ]]; then
    mv "$PWD/dist/千里眼.app" "$staging/previous.app"
fi
if ! mv "$app" "$PWD/dist/千里眼.app"; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" "$PWD/dist/千里眼.app"; fi
    exit 1
fi
mv -f "$archive" "$PWD/dist/FileSight.zip"
print '已打包未公证的构建：dist/FileSight.zip'
