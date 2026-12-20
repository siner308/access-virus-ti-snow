# Virus Standalone

Access Virus TI / TI2 / **Snow**를 DAW 없이 쓰는 macOS 독립 실행 앱입니다.

- 원래 Virus Control 화면(Access 로고가 있는 원래 스킨)을 창으로 띄웁니다.
- USB 드라이버(broker)가 앱 안에 들어 있습니다. 커널 확장 없이 Apple Silicon에서 바로 동작합니다.
- Virus의 USB 오디오를 고른 출력 장치(스피커, 오디오 인터페이스)로 내보냅니다.
- 연결된 MIDI 건반이 자동으로 잡힙니다.
- 화면 건반(마우스, PC 키보드)과 스텝 시퀀서로 노트를 찍어 연주할 수 있습니다.

## 구조

```
external/ti-revive    TI Revive (MIT, git submodule): 장비 모델, 원래 화면 렌더러, USB broker
app/                  이 레포의 호스트 앱
  host.*              VST3 호스트: 플러그인 로드, 처리 루프, MIDI → VST3 변환, 스텝 시퀀서
  audio_output.*      CoreAudio(AUHAL) 출력
  midi_input.*        CoreMIDI 입력 (Virus/TI Revive 포트는 되먹임 방지로 제외)
  access_setup.*      Access .pkg에서 필요한 파일만 꺼내기
  keyboard_view.*     화면 건반
  sequencer_view.*    스텝 시퀀서 그리드
  automation_view.*   피아노 롤 아래의 오토메이션 레인
  control_server.*    로컬 제어 소켓 (virus-mcp가 붙는다)
  mcp/                virus-mcp: Claude Code·Codex용 MCP 서버 (앱 조작, 매뉴얼 검색, 컨트롤 설명)
  au-mcp/             au-mcp: 다른 Audio Unit(Sylenth1, Drumazon 등)을 창 없이 다루는 MCP 서버
  lang.*              앱 문구 언어(한국어/영어)
  skin_patch.*        원본 Access 스킨의 한글 패치 (라벨을 지우고 한국어로 다시 그린 사본을 만든다)
  skin/labels-ko.tsv  한글 패치 표: 이미지, 라벨 칸, 영어, 한국어
  help/help-ko.tsv    컨트롤 설명(한국어): 무엇을 하는지, 올리고 내리면 어떻게 들리는지
  main.mm             창, 메뉴, 시작/종료 순서
cmake/broker.cmake    libusb 정적 빌드 + broker 빌드
cmake/mcp.cmake       virus-mcp, au-mcp 빌드
patches/ti-revive/    이 앱이 TI Revive에 더한 수정 (scripts/build.sh가 서브모듈에 적용): 0003은 플러그인 안의 제어 소켓
scripts/skin-labels.swift, skin-labels-ko.py
                      한글 패치 표를 만드는 도구 (macOS Vision OCR로 라벨 위치를 찾고 번역을 붙인다)
```

앱 번들 안의 구성:

```
Virus Standalone.app/Contents/
  MacOS/Virus Standalone      호스트
  PlugIns/TI Revive.vst3      플러그인 (앱만 쓰고 DAW에는 설치되지 않음)
  Helpers/tirevive-broker     USB broker (앱이 TIREVIVE_BROKER로 지정해 실행)
  Helpers/virus-mcp           MCP 서버 (Claude Code·Codex가 실행한다, 아래 "Claude Code·Codex에서 다루기")
  Helpers/au-mcp              다른 AU 플러그인용 MCP 서버 (아래 "다른 플러그인 (au-mcp)")
```

## 설치

[Releases](https://github.com/siner308/access-virus-ti-snow/releases)에서 `Virus-Standalone-<버전>-macOS-arm64.zip`을 받아 풀고,
`Virus Standalone.app`을 응용 프로그램 폴더로 옮깁니다. Apple 공증을 받은 앱이라 경고 없이 열립니다.

- 필요: Apple Silicon Mac, macOS 14.4 이상, Access 설치 파일 `Virus TI Software Suite 5.1.7.00.pkg` (아래 "첫 실행")
- 앱 안의 `Contents/Resources/Licenses`에 함께 들어 있는 것들의 라이선스가 있습니다.

## 빌드

```bash
git clone https://github.com/siner308/access-virus-ti-snow.git
```

```bash
brew install cmake ninja
```

```bash
scripts/build.sh
```

결과물은 `build/app/Virus Standalone.app`입니다. 서브모듈(TI Revive, VST3 SDK 일부)은 스크립트가 받습니다.

앱 아이콘: gitignore된 `local/AppIcon.icns`가 있으면(또는 `APP_ICON=<.icns 경로>`) 빌드에 넣습니다. 레포에는 아이콘이 없고, `scripts/release.sh`는 아이콘 없이 빌드합니다. 개인용으로 Access 로고 아이콘을 쓰려면 직접 `local/AppIcon.icns`를 만들어 두세요.

배포용(Developer ID 서명, Apple 공증, zip)은 `scripts/release.sh`로 만듭니다. 필요한 인증서와 공증 자격증명은 스크립트 첫머리에 적어 두었습니다.

서명: 키체인에 "Apple Development" 인증서가 있으면 그것으로, 없으면 ad-hoc으로 서명합니다(`CODESIGN_IDENTITY`로 직접 지정 가능). ad-hoc은 빌드할 때마다 서명이 바뀌어 macOS가 마이크 권한을 다시 묻습니다.

## 첫 실행

1. Virus를 USB 허브 없이 Mac에 바로 연결하고 전원을 켭니다.
2. 앱을 실행하면 마이크 권한을 묻습니다. 허용해야 Virus의 소리가 들어옵니다(macOS에는 Virus가 입력 장치로 보입니다).
3. Access 설치 파일 `Virus TI Software Suite 5.1.7.00.pkg`를 선택합니다. 설치는 하지 않고 아래만 꺼냅니다.
   - `~/Library/Application Support/Virus Standalone/Access/` : `Virus Control.bundle`(화면, 파라미터 정의), `firmware.bin`(ROM 뱅크)
   - `~/Library/Application Support/Access Music/Virus TI/Patches/` : 팩토리 패치 라이브러리 (이미 있는 파일은 건드리지 않음). Access 설치 프로그램이 쓰는 `/Library/...` 경로의 사용자 쪽 자리이고, iCloud가 내려 둘 수 있는 `~/Documents`는 피한다

TI Revive를 따로 설치해 `/Library/Application Support/Access Music/Virus TI/Common`에 파일이 있으면 그것을 씁니다.

## 사용법

| 기능 | 방법 |
|---|---|
| 출력 장치 | Virus 메뉴 > 출력 장치 |
| Snow 화면 / TI 화면 | Virus 메뉴 > 화면 (Snow는 4파트, TI는 16파트) |
| 키보드·시퀀서 패널 | 보기 > 키보드·시퀀서 보이기 (⌘K) |
| 화면 배치 | 보기 > 화면: Access 원본 (한 페이지씩, ⌘1) / 큰 화면 (여러 페이지 한꺼번에, ⌘2). 원본은 원래 Access 화면처럼 탭으로 한 페이지씩 봅니다. 두 스킨(Access 원본, Modern) 모두 됩니다. 아래 "큰 화면" |
| 스킨 | 보기 > 스킨: Access 원본 / Modern. 실행 중에 바로 바뀝니다 (TI Revive 설정 파일의 `skin-modern`, 플러그인 Options 페이지와 같은 설정) |
| 화면 건반 | 마우스로 누르기. 건반을 클릭해 포커스를 주면 PC 키보드 `A W S E D F T G Y H U J K O L P ;`로 연주, `Z`/`X` 옥타브, `C`/`V` 세기 |
| 시퀀서 (피아노 롤) | Logic의 피아노 롤처럼 편집합니다. 연필: 빈 곳 클릭 = 노트 (끌면 길이), 노트 끝 끌기 = 길이, 몸통 끌기 = 이동, ⌥ 끌기 = 복사. 포인터: 빈 곳 끌기 = 사각형 선택. 지우개: 클릭·끌기. ⌘ 클릭 = 보조 도구, ⇧ 클릭 = 선택 추가, 오른쪽 클릭 = 지우기, 끌면서 ⌃ = 격자 무시. ▶ 재생 (⌘R, Space) |
| 피아노 롤 키·스크롤 | ⌫ 지우기, ⌘A 전체 선택, ←→ 격자만큼 이동, ↑↓ 반음 (⇧ 옥타브), ⌥←→ 길이, ⌘Z / ⇧⌘Z 되돌리기, Esc 선택 해제. 스크롤 = 음역, ⇧ 스크롤·가로 스와이프 = 시간, ⌥ 스크롤·핀치 = 가로 줌, ⌘ 스크롤 = 세로 줌 |
| 격자 | 노트를 맞추는 단위: 1/4 ~ 1/64, 셋잇단(1/8T, 1/16T), 끄기. 새 노트는 마지막으로 만들거나 길이를 바꾼 노트의 길이를 따릅니다 |
| 세기 | 노트를 골라 두면 그 노트들의 세기, 아니면 새 노트의 세기. 노트 색이 세기를 나타냅니다 (약함 청록 → 셈 빨강) |
| 칸 (패턴 길이) | 16분음표 칸 수를 1~1024 사이에서 직접 입력하거나(Return) 목록·화살표로 고릅니다. 16칸 = 1마디. 줄이면 뒤쪽 노트는 지워지지 않고 숨었다가 다시 늘리면 돌아옵니다 |
| 스텝 입력 | "스텝 입력"을 켜고 건반을 누르면 커서 칸에 새 노트 길이로 찍히고 그 길이만큼 넘어갑니다. 동시에 누르면 화음 |
| 오토메이션 | 피아노 롤 아래 레인에 파라미터 값의 곡선을 그립니다 (DAW의 오토메이션처럼). 툴바 "오토메이션"에서 레인(1~8)을 고르고 파라미터를 고르거나 이름을 입력하면(Return) 지금 값으로 평평한 선이 생깁니다. 빈 곳 클릭 = 점 (격자에 맞춤), 점 끌기 = 옮기기 (⌃ = 격자 무시), 오른쪽 클릭·⌥ 클릭 = 지우기. 재생하면 그 파라미터가 곡선을 따라 움직이고 에디터 노브도 같이 움직입니다. 다른 레인의 곡선은 흐리게 보입니다. 목록에는 지금 채널의 파트 파라미터만 나옵니다. 파라미터는 플러그인이 DAW에 내보내는 자동화 파라미터와 같습니다. Virus로 가는 메시지는 레인마다 20ms에 한 번, 값이 1/127 넘게 바뀔 때만 보냅니다. 점은 패턴과 함께 저장되고 ⌘Z로 되돌릴 수 있습니다 |
| 채널 | 건반과 시퀀서가 보내는 MIDI 채널 (Snow 파트 1~4 = 채널 1~4) |
| 출력 레벨 | 아래 상태 줄의 "레벨": 앱이 출력 장치로 내보내는 소리의 크기(dBFS). 소리가 안 들릴 때 어디서 끊겼는지 보는 용도 |
| 설명 언어 | Virus 메뉴 > 설명 언어: 앱 언어 따름 / 한국어 / English. 앱과 스킨은 영어로 두고 컨트롤 설명(안내판, ? 도움말)만 한국어로 볼 수 있습니다 |
| 언어 | Virus 메뉴 > 언어: 자동(macOS 설정) / 한국어 / English. 앱의 메뉴·패널·안내 문구가 한 언어로만 나옵니다. 한국어면 원본 Access 스킨의 라벨과 컨트롤 설명(큰 화면의 안내판, ? > Explain the Controls)도 한국어로 나옵니다 (아래 "한글 패치"). 실행 중에 바꾸면 플러그인을 다시 불러 바로 바뀝니다 |

앱은 한 번에 하나만 실행됩니다. Virus는 한 프로그램만 쓸 수 있어서, 두 번째로 실행하면 이미 떠 있는 창을 앞으로 가져오고 끝납니다.

시퀀서가 재생 중이면 템포(BPM)와 재생 위치가 플러그인에 전달되므로, Virus의 아르페지에이터와 LFO 싱크가 시퀀서 템포를 따릅니다.

플러그인 상태(패치, 멀티 설정)는 종료할 때 `~/Library/Application Support/Virus Standalone/state-*.vststate`에 저장되고 다음 실행에 복원됩니다.

## Claude Code·Codex에서 다루기 (MCP)

앱 안에 AI를 넣지 않고, 앱 밖의 Claude Code나 Codex가 앱을 다루도록 MCP 서버(`virus-mcp`)를 함께 넣었습니다. 등록:

```bash
claude mcp add --scope user virus -- "/Applications/Virus Standalone.app/Contents/Helpers/virus-mcp"
```

```bash
codex mcp add virus -- "/Applications/Virus Standalone.app/Contents/Helpers/virus-mcp"
```

| 도구 | 하는 일 |
|---|---|
| `virus_status` | 앱 상태: 모델(Snow/TI), 템포, 재생 중인지, 패턴 칸 수, 채널, 출력 장치 |
| `virus_list_parameters`, `virus_get_parameter`, `virus_set_parameter` | 파라미터 찾기·읽기·바꾸기. 이름은 플러그인이 DAW에 내보내는 것과 같습니다 (`[1] Filter1 Cutoff`, `[n]` = 파트). 값은 0~1 또는 화면에 보이는 값(`"40"`, `"Saw"`) |
| `virus_list_named`, `virus_set_named` | 패치의 모든 파라미터를 경로로 (`Oscillator 1/Mode`, `Unison/Mode`, `Delay/Clock`). DAW 자동화 목록에 없는 페이지 B와 메뉴까지 됩니다. 값은 원래 숫자(min..max) 또는 보이는 글자(`"HyperSaw"`). 글로벌 설정과 멀티 라우팅은 막아 둡니다. DAW 안의 플러그인(Logic 등)에서만 |
| `virus_play_notes`, `virus_send_midi`, `virus_all_notes_off` | 노트 연주, MIDI 보내기 (노트, 압력, CC, 피치 벤드만), 소리 끄기 |
| `virus_get_pattern`, `virus_set_pattern`, `virus_transport` | 피아노 롤 패턴과 오토메이션 레인 읽기·쓰기, 재생·템포 |
| `manuals_list`, `manuals_search`, `manuals_read_page` | Access 매뉴얼 PDF 찾기와 페이지 읽기 (영어로 검색) |
| `controls_explain` | 컨트롤 설명 (한국어, `app/help/help-ko.tsv`) |

- 앱 조작 도구는 앱이 실행 중일 때만 됩니다. MCP 서버는 앱이 여는 `~/Library/Application Support/Virus Standalone/control.sock`(이 사용자만 쓸 수 있는 Unix 소켓)으로 앱에 요청합니다.
- 장비 보호: SysEx, 프로그램 체인지, 패치 저장(store) 도구는 없습니다. 파라미터·MIDI 변경은 앱이 초당 60개(한꺼번에 120개)까지만 받습니다. 시간에 따라 움직이는 값은 오토메이션 레인으로 넣습니다.
- 소켓으로 바꾼 패턴은 ⌘Z로 되돌릴 수 있습니다.

### 다른 플러그인 (au-mcp)

Virus 말고도 이 Mac에 설치된 Audio Unit 악기와 이펙트(Sylenth1, Drumazon, Apple의 AUDistortion·AUNBandEQ 등)를 Claude Code·Codex에서 다루는 MCP 서버 `au-mcp`도 함께 들어 있습니다. 플러그인 창은 열지 않습니다.

```bash
claude mcp add --scope user au -- "/Applications/Virus Standalone.app/Contents/Helpers/au-mcp"
```

| 도구 | 하는 일 |
|---|---|
| `au_list` | 설치된 AU 악기·이펙트 (네이티브와 Intel 전용 모두) |
| `au_rack_open`, `au_rack_close`, `au_racks` | 악기 하나 + 이펙트 체인("rack")을 띄우고 닫기 (`arch`로 arm64/x86_64 워커를 고를 수 있다) |
| `au_params`, `au_set` | 파라미터 읽기·바꾸기 (id 또는 이름, 플러그인 단위 값·표시 문자열·0~1) |
| `au_presets`, `au_load_preset`, `au_save_preset` | 팩토리 프리셋, `.aupreset` 불러오기·저장 |
| `au_render` | 노트(박 단위)와 CC를 넣어 체인 출력을 24비트 WAV로 렌더. 호스트 트랜스포트는 기본으로 "멈춤"으로 알린다 (`host_playing`으로 바꾼다) |

- rack마다 작업 프로세스가 따로 돕니다. Intel 전용 플러그인은 그 프로세스를 Rosetta(`arch -x86_64`)로 띄우므로 `au-mcp`는 arm64+x86_64로 빌드됩니다. 플러그인이 죽어도 MCP 서버는 살아 있고 그 rack만 닫힙니다.
- `au_save_preset`의 기본 위치는 `~/Library/Audio/Presets/<제조사>/<플러그인>/`이라 Logic의 같은 플러그인 프리셋 메뉴에서 그 소리를 불러올 수 있습니다.
- 창을 그리는 코드에서 죽는 오래된 플러그인(예: Rosetta Logic 안의 Drumazon 1.6)도 창 없이 띄우면 소리는 냅니다.
- Drumazon 1.6이 MIDI 노트로 악기를 치지 않으면 등록되지 않은 데모 상태입니다 (D16 키 파일이 없으면 "Internal Sequencer mode is permanently on": 노트는 패턴을 시작할 뿐입니다). 창과는 상관없습니다. 등록 전에는 악기 하나를 솔로로 두고 `host_playing: true`로 렌더해 내장 패턴의 첫 타격을 원샷으로 받아 쓸 수 있습니다.

### Logic·GarageBand에서 (DAW 안의 Virus)

곡은 DAW에서 만들고 Virus는 그 안의 악기로 쓸 때도 같은 `virus` MCP로 Virus를 다룹니다. 이 레포의 수정이 들어간 TI Revive Audio Unit을 설치합니다:

```bash
./scripts/install-au.sh
```

- `~/Library/Audio/Plug-Ins/Components/TI Revive (Snow).component`가 설치됩니다 (`AU_KINDS="snow ti"`면 TI용도). Logic에서 소프트웨어 악기 트랙에 "TI Revive (Snow)"를 넣습니다.
- 플러그인이 `~/Library/Application Support/Virus Standalone/plugin.sock`을 엽니다. `virus-mcp`는 앱의 `control.sock`이 없으면 이 소켓에 붙습니다 (`virus_status`의 `host`가 `"plugin"`).
- DAW 안에서는 상태, 파라미터(이름으로 찾기·읽기·바꾸기), 노트·MIDI만 됩니다. 패턴과 재생은 DAW의 것이라 DAW용 MCP로 다룹니다. 여기서 바꾼 파라미터는 손으로 노브를 돌린 것처럼 DAW에 전달되고, DAW 오토메이션이 쓰기 모드면 기록됩니다.
- 플러그인이 띄우는 USB 브로커도 함께 `~/Library/Application Support/Virus Standalone/tirevive-broker`에 설치됩니다 (관리자 권한 없이).
- 플러그인은 Access 파일을 시스템 위치에 더해 이 앱의 폴더(`~/Library/Application Support/Virus Standalone/Access`)에서도 찾습니다. 앱에서 한 번 설정했으면 DAW에서 따로 설치할 것이 없습니다.
- Virus는 한 번에 한 프로그램만 쓸 수 있어서, DAW에서 쓰는 동안에는 이 앱을 끄세요. 트랙 여러 개에 플러그인을 넣으면 처음 연 것 하나만 소켓을 엽니다.
- 매뉴얼은 `~/Library/Application Support/Virus Standalone/Manuals/pdf/`의 PDF를 읽습니다 (Access 자료라 레포와 앱에는 들어 있지 않습니다. virus.info에서 받아 넣습니다). 처음 검색할 때 글자를 꺼내 `Manuals/cache/`에 저장하느라 십여 초 걸리고, 그다음부터는 바로 나옵니다.

## 큰 화면

보기 > 화면: 큰 화면(⌘2)을 고르면 여러 페이지가 한 창(원본 스킨 2317×938, Modern 스킨은 약 2290 폭 + 키보드·시퀀서 패널)에 함께 나옵니다.
Modern 스킨에서도 같은 배치이고, 복사된 페이지 사이는 Modern 카드 간격과 같게 붙였습니다.
소리를 만들 때 같이 만지는 것끼리 붙였습니다:

```
┌──────┬────────────────┬────────────────┬────────────────┐
│ 탭   │ 탭으로 고른 페이지 │ OSC            │ FILTER         │
│ 파트 │ (Easy, Browser, │ 오실레이터, 믹서 │ 필터, 엔벨로프  │
│ 1~4  │  Arp, FX 2 ...) │                │                │
├──────┼────────────────┼────────────────┼────────────────┤
│ 안내판│ LFO            │ MATRIX         │ FX 1           │
└──────┴────────────────┴────────────────┴────────────────┘
```

- 복사된 페이지도 원래 페이지와 똑같이 동작합니다 (TI Revive의 페이지를 그대로 옮겨 놓은 것).
- 왼쪽 아래 안내판에는 마우스로 가리킨 컨트롤이 무엇을 하는지가 나옵니다. 도움말 모드를 켜지 않아도 됩니다.
  - 메뉴를 열고 선택지(파형, 필터 종류, 모듈레이션 소스·대상, 이펙트 종류 등)를 가리키면 그 선택지의 설명이 나옵니다 (선택지 약 630개, 한국어 설명일 때).
  - 메뉴 컨트롤을 가리키면 지금 고른 값의 뜻도 함께 나옵니다.
  - 브라우저에서 패치를 가리키면 그 패치의 카테고리, 오실레이터·필터 방식, 아르페지에이터, 소프트 노브 이름을 패치 데이터에서 읽어 보여 줍니다.
  - 소프트 노브를 가리키면 이 패치에서 그 노브가 실제로 움직이는 파라미터와 이름의 보통 뜻이 나옵니다.
- 배치는 신스 연주자 관점의 리뷰와 커뮤니티(virus.info, KVR, Gearspace, Osirus 스킨 이슈) 의견을 바탕으로
  정했습니다: Osc ↔ Filter 왕복이 가장 잦고(Analog 필터의 새츄레이션은 Osc Volume이 정함), LFO와 매트릭스는
  같이 봐야 하며, Browser·Common·Arp는 소리를 만드는 동안 덜 씁니다.
- Access 원본 스킨과 Modern 스킨 모두에서 쓸 수 있습니다. 설정은 TI Revive 설정 파일의 `layout-wide=on`.

컨트롤 설명(`app/help/help-ko.tsv`)은 TI Revive의 영어 설명(MIT)을 연주자 관점으로 다시 쓴 것입니다. 앱이
`VTI_HELP_TEXT`로 이 파일을 플러그인에 알려 주고, 한국어일 때는 영어 설명을 섞지 않습니다.

## 라이선스와 상표

- 이 레포의 코드: MIT
- TI Revive: MIT (`external/ti-revive/LICENSE`, `THIRD-PARTY-NOTICES.txt`)
- broker는 libusb 1.0.30(LGPL-2.1)을 정적 링크합니다. 배포판에는 libusb 소스(`libusb-1.0.30.tar.bz2`)를 릴리즈에 함께 올리고, broker의 소스와 빌드 스크립트(`cmake/broker.cmake`)는 이 레포에 있어 수정한 libusb로 다시 빌드할 수 있습니다.
- Access 소프트웨어(화면 이미지, XML, 펌웨어)는 이 레포와 앱에 들어 있지 않습니다. 실행할 때 사용자의 Access 설치 파일에서 읽습니다.
- Access, Virus는 Access Music Electronics GmbH의 상표입니다. 이 프로젝트는 Access Music 또는 Kemper와 관계가 없습니다.

## 한글 패치 (원본 Access 스킨)

원본 스킨의 글자는 PNG 그림에 박혀 있습니다. 언어가 한국어면 앱이 실행할 때 사용자의 Access 파일을 바탕으로
라벨 자리를 지우고 한국어를 그린 사본을 `~/Library/Application Support/Virus Standalone/Access-ko`에 만들고
(고친 PNG만 새 파일, 나머지는 원본을 가리키는 링크), 플러그인이 그 폴더를 읽게 합니다. 한 번 만든 사본은 표나
원본이 바뀔 때까지 다시 쓰입니다. 이 레포에는 Access 그림이 들어 있지 않습니다: `app/skin/labels-ko.tsv`는
라벨의 좌표와 단어뿐입니다.

- 바꾸는 것: 페이지 단추, 섹션 제목, 노브·슬라이더 라벨 (약 550곳). LP/HP, S&H 같은 약어, 숫자, 로고, 값 표시
  창 안의 작은 글자는 그대로 둡니다.
- 글꼴: macOS의 Apple SD Gothic Neo.
- 표를 고치려면: `swift scripts/skin-labels.swift <Virus Control.bundle/Contents/Resources> <이미지...> > ocr.tsv`
  로 라벨을 찾고, `scripts/skin-labels-ko.py`의 FIX(OCR 오독), SPLIT(붙어 읽힌 라벨), STACK(두 줄 라벨),
  KO(번역)를 고친 뒤 `python3 -I scripts/skin-labels-ko.py ocr.tsv > app/skin/labels-ko.tsv`.

Modern 스킨(보기 > 스킨: Modern)은 글자를 직접 그리는 TI Revive의 스킨입니다. 글자가 칸을 넘치던 곳 두 군데
(Snow 파트 볼륨 아래의 숫자, 필터 휠의 종류 이름)는 `patches/ti-revive/`의 수정으로 고쳤습니다. Modern 스킨의
한국어 번역은 아직 없습니다.
