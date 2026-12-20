#!/bin/bash
# release.sh - 배포용 Virus Standalone을 만든다: Developer ID 서명(hardened runtime) → Apple 공증 → staple → zip
#   결과: build/release/Virus-Standalone-<버전>-macOS-<arch>.zip (RELEASE_DIR로 폴더를 바꿀 수 있다)
#   필요 (한 번만):
#     1. 키체인의 "Developer ID Application" 인증서 (Xcode > Settings > Accounts > Manage Certificates)
#     2. 공증 자격증명 프로필: xcrun notarytool store-credentials virus-standalone --apple-id <Apple ID> --team-id <팀 ID>
#        (암호는 appleid.apple.com에서 만든 앱 암호)
#   DEVELOPER_ID로 인증서를, NOTARY_PROFILE로 프로필 이름(기본 virus-standalone)을 바꿀 수 있다
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${RELEASE_DIR:-$ROOT/build/release}"
PROFILE="${NOTARY_PROFILE:-virus-standalone}"
ID="${DEVELOPER_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Developer ID Application/ {print $2; exit}')}"
if [ -z "$ID" ]; then
    echo "release: 키체인에 Developer ID Application 인증서가 없습니다 (위 설명 1)" >&2
    exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "release: 공증 자격증명 프로필 '$PROFILE'이 없습니다 (위 설명 2)" >&2
    exit 1
fi
# 빌드는 ad-hoc 서명으로 하고 아래에서 안쪽부터 Developer ID로 다시 서명한다
mkdir -p "$OUT"
# 배포판에는 개인용 아이콘(local/AppIcon.icns)을 넣지 않는다
BUILD_DIR="$OUT/build" CODESIGN_IDENTITY=- APP_ICON= "$ROOT/scripts/build.sh"
APP="$OUT/build/Virus Standalone.app"
if [ -e "$APP/Contents/Resources/AppIcon.icns" ]; then
    echo "release: 배포판에 개인용 아이콘이 들어 있습니다" >&2
    exit 1
fi
VER=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
ARCHS=$(lipo -archs "$APP/Contents/MacOS/Virus Standalone" | tr ' ' '+')
sign() { codesign --force --timestamp --options runtime --sign "$ID" "$@"; }
sign "$APP/Contents/Helpers/tirevive-broker"
sign "$APP/Contents/Helpers/virus-mcp"
sign "$APP/Contents/Helpers/au-mcp"
sign "$APP/Contents/PlugIns/TI Revive.vst3"
sign --entitlements "$ROOT/app/entitlements.plist" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
ZIP="$OUT/Virus-Standalone-$VER-macOS-$ARCHS.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
# 공증: 거절되면 Apple의 기록(무엇이 문제인지)을 보여 주고 멈춘다
RESULT=$(xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait --output-format json)
echo "$RESULT"
STATUS=$(plutil -extract status raw - <<<"$RESULT")
if [ "$STATUS" != "Accepted" ]; then
    xcrun notarytool log "$(plutil -extract id raw - <<<"$RESULT")" --keychain-profile "$PROFILE" >&2 || true
    echo "release: 공증 결과 $STATUS" >&2
    exit 1
fi
# 공증 표를 앱에 붙여(staple) 인터넷 없이도 열리게 하고, 붙인 앱으로 zip을 다시 만든다
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP"
echo "release: $ZIP"
