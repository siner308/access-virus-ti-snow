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
  lang.*              앱 문구 언어(한국어/영어)
  main.mm             창, 메뉴, 시작/종료 순서
cmake/broker.cmake    libusb 정적 빌드 + broker 빌드
```

앱 번들 안의 구성:

```
Virus Standalone.app/Contents/
  MacOS/Virus Standalone      호스트
  PlugIns/TI Revive.vst3      플러그인 (앱만 쓰고 DAW에는 설치되지 않음)
  Helpers/tirevive-broker     USB broker (앱이 TIREVIVE_BROKER로 지정해 실행)
```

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
| 스킨 | 보기 > 스킨: Access 원본 / Modern. 실행 중에 바로 바뀝니다 (TI Revive 설정 파일의 `skin-modern`, 플러그인 Options 페이지와 같은 설정) |
| 화면 건반 | 마우스로 누르기. 건반을 클릭해 포커스를 주면 PC 키보드 `A W S E D F T G Y H U J K O L P ;`로 연주, `Z`/`X` 옥타브, `C`/`V` 세기 |
| 스텝 시퀀서 | 그리드를 클릭/드래그해 노트를 찍고 ▶ 재생 (⌘R, 건반 포커스일 때 Space). 스크롤로 음역 이동 |
| 스텝 입력 | "스텝 입력"을 켜고 건반을 누르면 커서 칸에 찍히고 다음 칸으로 넘어갑니다. 동시에 누르면 화음 |
| 채널 | 건반과 시퀀서가 보내는 MIDI 채널 (Snow 파트 1~4 = 채널 1~4) |
| 출력 레벨 | 아래 상태 줄의 "레벨": 앱이 출력 장치로 내보내는 소리의 크기(dBFS). 소리가 안 들릴 때 어디서 끊겼는지 보는 용도 |
| 언어 | Virus 메뉴 > 언어: 자동(macOS 설정) / 한국어 / English. 앱의 메뉴·패널·안내 문구가 한 언어로만 나옵니다. Access 플러그인 화면은 원래 영어뿐입니다 |

앱은 한 번에 하나만 실행됩니다. Virus는 한 프로그램만 쓸 수 있어서, 두 번째로 실행하면 이미 떠 있는 창을 앞으로 가져오고 끝납니다.

시퀀서가 재생 중이면 템포(BPM)와 재생 위치가 플러그인에 전달되므로, Virus의 아르페지에이터와 LFO 싱크가 시퀀서 템포를 따릅니다.

플러그인 상태(패치, 멀티 설정)는 종료할 때 `~/Library/Application Support/Virus Standalone/state-*.vststate`에 저장되고 다음 실행에 복원됩니다.

## 라이선스와 상표

- 이 레포의 코드: MIT
- TI Revive: MIT (`external/ti-revive/LICENSE`, `THIRD-PARTY-NOTICES.txt`)
- broker는 libusb(LGPL-2.1)를 정적 링크합니다. 앱을 배포하려면 LGPL 조건(libusb 소스 제공, 재링크 가능한 오브젝트 제공 등)을 따라야 합니다.
- Access 소프트웨어(화면 이미지, XML, 펌웨어)는 이 레포와 앱에 들어 있지 않습니다. 실행할 때 사용자의 Access 설치 파일에서 읽습니다.
- Access, Virus는 Access Music Electronics GmbH의 상표입니다. 이 프로젝트는 Access Music 또는 Kemper와 관계가 없습니다.
