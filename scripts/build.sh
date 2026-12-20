#!/bin/bash
# build.sh - Virus Standalone.app을 빌드한다 (결과: build/app/Virus Standalone.app)
#   필요: Xcode(또는 Command Line Tools), cmake, ninja (brew install cmake ninja)
#   BUILD_DIR로 빌드 폴더를 바꿀 수 있다 (기본: 레포의 build/app)
#   TARGETS(빌드할 타깃, 기본 VirusStandalone)와 EXTRA_CMAKE(cmake 옵션 더하기)는 scripts/install-au.sh가 쓴다
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${BUILD_DIR:-$ROOT/build/app}"
git -C "$ROOT" submodule update --init external/ti-revive
# VST3 SDK는 TI Revive가 쓰는 부분만 받는다 (doc, tutorials 제외)
git -C "$ROOT/external/ti-revive" submodule update --init --depth 1 native/external/vst3sdk
git -C "$ROOT/external/ti-revive/native/external/vst3sdk" submodule update --init --depth 1 \
    base pluginterfaces public.sdk vstgui4 cmake
# 이 앱이 TI Revive에 더한 수정 (patches/ti-revive/*.patch): 아직 안 들어간 것만 적용한다
for p in "$ROOT"/patches/ti-revive/*.patch; do
    [ -e "$p" ] || continue
    if git -C "$ROOT/external/ti-revive" apply --reverse --check "$p" 2>/dev/null; then
        continue # 이미 적용됨
    fi
    git -C "$ROOT/external/ti-revive" apply "$p"
done
# 일부 Command Line Tools의 SDK는 링크가 깨진다(TI Revive E098): Xcode가 고른 SDK를 쓴다
SDK="${SDKROOT:-$(xcrun --show-sdk-path)}"
# 서명: CODESIGN_IDENTITY가 없으면 키체인의 첫 "Apple Development" 인증서, 그것도 없으면 ad-hoc(-).
# 고정된 인증서로 서명해야 macOS가 다시 빌드한 앱을 같은 앱으로 보고 마이크 권한을 유지한다
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
# 바이너리에 남는 소스 경로(assert의 __FILE__ 등)를 레포 기준 상대경로로: 내려받은 사람에게 이 Mac의 폴더가 보이지 않게
MAP=()
case "$ROOT" in *" "*) ;; *)
    for l in C CXX OBJC OBJCXX; do MAP+=("-DCMAKE_${l}_FLAGS=-ffile-prefix-map=$ROOT=."); done ;;
esac
# 앱 아이콘: APP_ICON(.icns 경로)이나 gitignore된 local/AppIcon.icns가 있으면 넣는다. 레포와 배포판에는 아이콘이 없다
ICON="${APP_ICON-$ROOT/local/AppIcon.icns}"
[ -n "$ICON" ] && [ -f "$ICON" ] || ICON=""
cmake -S "$ROOT" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="${ARCH:-$(uname -m)}" \
    -DCMAKE_OSX_SYSROOT="$SDK" -DVS_CODESIGN_IDENTITY="$IDENTITY" -DVS_APP_ICON="$ICON" "${MAP[@]}" ${EXTRA_CMAKE:-}
TARGETS="${TARGETS:-VirusStandalone}"
cmake --build "$BUILD" --target $TARGETS
[ "$TARGETS" = VirusStandalone ] && echo "built: $BUILD/Virus Standalone.app" || echo "built: $TARGETS in $BUILD"
