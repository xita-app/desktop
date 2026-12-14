#!/bin/bash
# Xita.app 을 만든다: swift build(release) → dist/Xita.app (Info.plist·서명).
# xita cli·xitad 데몬을 Contents/Helpers 에 넣는다 (앱이 데몬 등록·CLI 링크를 한다).
#
#   scripts/bundle.sh            dist/Xita.app 만들기
#   scripts/bundle.sh --install  만든 뒤 /Applications/Xita.app 으로 바꿔 넣기
#
# 버전: VERSION 파일. release.sh 는 XITA_RELEASE(예: 0.1.0-beta.12)를 넣는다.
# xita·xitad: XITA_CORE_BIN 폴더 (release.sh 는 core 릴리스를 받아 넣는다). 없으면 ../core/target/release.
# 서명: XITA_SIGN_IDENTITY(기본 "Xita Local") 인증서가 있으면 그것으로, 없으면 ad-hoc.
# 같은 인증서로 서명해야 macOS 권한 허용이 빌드마다 초기화되지 않는다.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="$(tr -d '[:space:]' < VERSION)"
# 로컬 빌드는 릴리스 버전을 넣지 않는다 (`xita update` 가 local build 로 보고 릴리스로 바꿀 수 있게)
RELEASE="${XITA_RELEASE:-}"
BUILD="${GITHUB_RUN_NUMBER:-0}"
APP="dist/Xita.app"
IDENTITY="${XITA_SIGN_IDENTITY:-Xita Local}"
CORE_BIN="${XITA_CORE_BIN:-$ROOT/../core/target/release}"
for b in xita xitad; do
	[[ -x "$CORE_BIN/$b" ]] || { echo "✗ $CORE_BIN/$b 가 없다 (core 에서 cargo build --release 또는 XITA_CORE_BIN)" >&2; exit 1; }
done

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Xita"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN" "$APP/Contents/MacOS/Xita"
cp "$CORE_BIN/xita" "$CORE_BIN/xitad" "$APP/Contents/Helpers/"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# 데몬 등록용 plist: 앱이 SMAppService 로 데몬을 등록할 때 Contents/Library/LaunchAgents 에서 읽는다 (Sources/Xita/Setup.swift).
# 서명 전에 넣어야 앱 서명에 봉인된다.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp "$ROOT/Sources/Xita/Resources/Library/LaunchAgents/app.xita.xitad.plist" "$APP/Contents/Library/LaunchAgents/"
plutil -lint "$APP/Contents/Library/LaunchAgents/app.xita.xitad.plist" >/dev/null
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>app.xita.desktop</string>
  <key>CFBundleName</key><string>Xita</string>
  <key>CFBundleDisplayName</key><string>Xita</string>
  <key>CFBundleExecutable</key><string>Xita</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
$( [[ -n "$RELEASE" ]] && echo "  <key>XitaRelease</key><string>${RELEASE}</string>" )
$( [[ -n "${XITA_CORE_RELEASE:-}" ]] && echo "  <key>XitaCoreRelease</key><string>${XITA_CORE_RELEASE}</string>" )
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>app.xita.desktop</string>
    <key>CFBundleURLSchemes</key><array><string>xita</string></array>
  </dict></array>
  <key>NSAppleEventsUsageDescription</key><string>xita cli 알림을 누르면 그 터미널 탭으로 이동합니다.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# 안쪽(Helpers)부터 서명하고 앱은 마지막에 (--deep 은 쓰지 않는다)
# Developer ID 인증서면 강화된 런타임 + 보안 타임스탬프(기본값)로 서명해 공증을 통과하게 한다
IDS="$(security find-identity -p codesigning)"
if [[ "$IDS" == *"\"$IDENTITY\""* ]]; then
	if [[ "$IDENTITY" == "Developer ID"* ]]; then
		SIGN=(-s "$IDENTITY" --options runtime)
		echo "› 서명 ($IDENTITY · 강화된 런타임, 공증 대상)"
	else
		SIGN=(-s "$IDENTITY" --timestamp=none)
		echo "› 서명 ($IDENTITY)"
	fi
else
	SIGN=(-s -)
	echo "! 인증서 '$IDENTITY' 가 없어 ad-hoc 서명 (권한이 빌드마다 초기화될 수 있다)"
fi
codesign --force "${SIGN[@]}" -i app.xita.cli "$APP/Contents/Helpers/xita"
codesign --force "${SIGN[@]}" -i app.xita.xitad "$APP/Contents/Helpers/xitad"
codesign --force "${SIGN[@]}" -i app.xita.desktop "$APP"
codesign --verify --strict "$APP"
echo "✓ $APP (${RELEASE:-local build})"

if [[ "${1:-}" == "--install" ]]; then
	DEST="/Applications/Xita.app"
	pkill -x Xita 2>/dev/null || true
	rm -rf "$DEST.old"
	[[ -d "$DEST" ]] && mv "$DEST" "$DEST.old"
	ditto "$APP" "$DEST"
	rm -rf "$DEST.old"
	echo "✓ 설치: $DEST"
fi
