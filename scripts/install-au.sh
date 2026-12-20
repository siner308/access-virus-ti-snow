#!/bin/bash
# install-au.sh - TI Revive Audio Unit(이 레포의 수정 포함: virus-mcp 제어 소켓)을 빌드해 이 사용자에게 설치한다.
# Logic Pro, GarageBand에서 Virus를 쓰면서 Claude Code·Codex(virus-mcp)로 파라미터를 이름으로 바꿀 수 있다.
#   AU_KINDS: snow(기본) / ti / "snow ti"   결과: ~/Library/Audio/Plug-Ins/Components/TI Revive*.component
#   AU_UNIVERSAL=1: arm64와 x86_64를 함께 (Rosetta로 연 Logic에서도 뜬다)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# AU_UNIVERSAL=1: Intel 사본도 넣는다 (Logic을 Rosetta로 열어 Intel 전용 플러그인과 함께 쓸 때)
if [ "${AU_UNIVERSAL:-0}" = 1 ]; then
    export ARCH="arm64;x86_64"
    BUILD="${BUILD_DIR:-$ROOT/build/au-universal}"
else
    BUILD="${BUILD_DIR:-$ROOT/build/au}"
fi
DEST="$HOME/Library/Audio/Plug-Ins/Components"
targets=()
for k in ${AU_KINDS:-snow}; do
    case "$k" in
        snow) targets+=(VirusTINative_AU_Snow) ;;
        ti) targets+=(VirusTINative_AU) ;;
        *) echo "AU_KINDS: snow 또는 ti" >&2; exit 1 ;;
    esac
done
BUILD_DIR="$BUILD" TARGETS="${targets[*]} vs_broker" EXTRA_CMAKE="-DVS_BUILD_AU=ON" "$ROOT/scripts/build.sh"
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
mkdir -p "$DEST"
for t in "${targets[@]}"; do
    [ "$t" = VirusTINative_AU_Snow ] && name="TI Revive (Snow)" || name="TI Revive"
    src="$BUILD/tirevive/AU/$name.component"
    [ -d "$src" ] || src="$(find "$BUILD" -name "$name.component" -maxdepth 4 -type d | head -1)"
    # 컴포넌트는 다시 링크될 때만 VST3 사본을 바꾼다: 플러그인만 바뀌어도 새 사본이 들어가게 직접 넣는다
    res="$src/Contents/Resources"
    rm -rf "$res/plugin.vst3"
    ditto "$BUILD/VST3/Release/TI Revive.vst3" "$res/plugin.vst3"
    [ "$t" = VirusTINative_AU_Snow ] && touch "$res/plugin.vst3/Contents/Resources/snow-first"
    codesign --force --deep --sign "$IDENTITY" "$src"
    rm -rf "$DEST/$name.component"
    ditto "$src" "$DEST/$name.component"
    echo "installed: $DEST/$name.component"
done
# 플러그인은 USB를 맡는 브로커를 띄워야 한다: 관리자 설치 없이 이 사용자 폴더에 둔다 (패치 0003이 여기서 찾는다)
SUP="$HOME/Library/Application Support/Virus Standalone"
mkdir -p "$SUP"
install -m 755 "$BUILD/broker/mac/tirevive-broker" "$SUP/tirevive-broker"
codesign --force --sign "$IDENTITY" "$SUP/tirevive-broker"
echo "broker: $SUP/tirevive-broker"
# Audio Unit 목록을 다시 읽게 한다 (Logic은 다음 실행 때 플러그인 관리자에서 검사한다)
killall -9 AudioComponentRegistrar 2>/dev/null || true
