#!/usr/bin/env python3
"""원본 Access 스킨의 한글 패치 표(app/skin/labels-ko.tsv)를 만든다.

  swift scripts/skin-labels.swift <Resources> <이미지...> > ocr.tsv
  python3 -I scripts/skin-labels-ko.py ocr.tsv > app/skin/labels-ko.tsv

입력은 skin-labels.swift의 OCR 결과(이미지, 폭, 높이, x, y, w, h, 신뢰도, 글자, 단어 칸)다. OCR이 잘못 읽은
글자는 FIX로 고치고, 붙어 읽힌 라벨은 SPLIT으로 단어 수대로 나누며, 위아래 두 줄 라벨(ENV / AMT)은 합친다.
KO에 없는 글자(숫자, 로고, LP/HP 같은 약어)는 원래대로 둔다. 번역이 빠진 글자는 표준 오류로 알려 준다.

출력: 이미지, 폭, 높이, x, y, w, h, 영어, 한국어 (한국어의 \\n은 줄바꿈), 맞춤 (c 가운데, r 오른쪽)
"""
import sys
from collections import defaultdict

# OCR이 잘못 읽은 것 -> 바른 영어
FIX = {
    "OSO": "OSC", "JSO": "OSC", "380": "OSC", "OEС": "OSC",
    "SOFT KNO8 1": "SOFT KNOB 1", "CHOAUS MIX": "CHORUS MIX", "REVERO SENO": "REVERB SEND",
    "effeCtS": "EFFECTS", "FILTEA": "FILTER", "047": "LFO", "МАТАІX": "MATRIX", "OAOWEEA": "BROWSER",
    "FX E": "FX 2", "CONFIS": "CONFIG", "UTILITY.": "UTILITY", "PATGHI": "PATCH",
    "H-SAVV": "H-SAW", "H-SAN": "H-SAW", "LINE": "LINK", "HOLO": "HOLD", "S& G": "S&G",
    "FILTER GAH": "FILTER GAIN", "PAH": "PAN", "RESD T+E": "RESO 1+2", "PW 1+": "PW 1+2",
    "MIO": "MID", "FREO": "FREQ", "ORIVE": "DRIVE", "SteREO": "STEREO", "SteReo": "STEREO",
    "KNOE NAME": "KNOB NAME", "uP": "UP", "LOWPASS3": "LOWPASS 3",
    "CATEGORY 1-": "CATEGORY 1", "- SOURCE": "SOURCE", "• SMOOTH MODE": "SMOOTH MODE",
    "- PART DETUNE -": "PART DETUNE", "VEL•": "VEL", "ENV•OSC 2": "ENV>OSC 2",
    "FILTER /AUX ENVELOPES": "FILTER/AUX ENVELOPES", "FILTER/AUX ENVELOPES &": "FILTER/AUX ENVELOPES",
    "FILTER COMMONA'": "FILTER COMMON", "ENV FOLLOWERA": "ENV FOLLOWER", "PHÅSER": "PHASER",
    "FILTER BÅNK": "FILTER BANK", "FILTER BANKAI": "FILTER BANK", "DISTORTION &": "DISTORTION",
    "ARPEGGIÄTOR SETTINGS": "ARPEGGIATOR SETTINGS", "SLOT S": "SLOT 5",
    "OSCILLATOR 1 •'": "OSCILLATOR 1", "OSCILLATOR 2 •1": "OSCILLATOR 2", "/ OSCILLATOR 2": "OSCILLATOR 2",
    "OSCILLATOR COMMON А": "OSCILLATOR COMMON", "/ NOISE": "NOISE", "/ OSCILLATOR COMMON": "OSCILLATOR COMMON",
    "CLOCK-": "CLOCK", "- PULSE WIDTH•": "PULSE WIDTH", "FULSE WOTH": "PULSE WIDTH", "- SYNC": "SYNC",
    "CLASSIC OCO": "CLASSIC DCO", "NOSINN": "UNISON", "SYNC 1*2": "SYNC 1>2", "OSC1": "OSC 1", "LO50": None, "ans": None, "₴ 050": None, "ASION": None,
    "S ' SLOPE \" R": None, "ẠỊSLOPE": None,
}

# 붙어 읽힌 라벨: 바른 영어 -> 단어 수 (차례대로)
SPLIT = {
    "PHASE INIT VEL• PW": [("PHASE INIT", 2), ("VEL>PW", 2)],
    "DETUNE PAN SPRO LFO PHS": [("DETUNE", 1), ("PAN SPRD", 2), ("LFO PHS", 2)],
    "F-SHIFT F-SPREAD DETUNE INTERPOL": [("F-SHIFT", 1), ("F-SPREAD", 1), ("DETUNE", 1), ("INTERPOL", 1)],
    "DETUNE INTERPOL": [("DETUNE", 1), ("INTERPOL", 1)],
    "SYNC AMT VEL • SYNC ENV* SYNC": [("SYNC AMT", 2), ("VEL>SYNC", 3), ("ENV>SYNC", 2)],
    "FREQ STEREO PHASE": [("FREQ", 1), ("STEREO PHASE", 2)],
    "ATTACK RELEASE": [("ATTACK", 1), ("RELEASE", 1)],
    "SUSTAIN RELEASE": [("SUSTAIN", 1), ("RELEASE", 1)],
    "SLOW FAST": [("SLOW", 1), ("FAST", 1)],
    "TREBLE BOOST HI CUT": [("TREBLE BOOST", 2), ("HI CUT", 2)],
    "SEMITONE DETUNE": [("SEMITONE", 1), ("DETUNE", 1)],
    "ENVAMT FILTER BAL": [("ENVAMT", 1), ("FILTER BAL", 2)],
    "WAVE SEL SEMITONE": [("WAVE SEL", 2), ("SEMITONE", 1)],
}

# 위아래 두 줄로 놓인 라벨: "윗줄 아랫줄" -> 한국어 (\n: 줄바꿈)
STACK = {
    "ENV AMT": "엔벨\n양",
    "KEY FLW": "키\n추종", "PATCH UTILITY": "패치\n도구", "SUB OSC": "서브\n오실",
    "STARTING UP": "시작\n중", "SEMI TONE": "반음", "VEL OSC 1": "벨로\n오실 1", "VEL OSC 2": "벨로\n오실 2",
}

# 영어 -> 한국어
KO = {
    # 페이지 단추
    "EASY": "간편", "BROWSER": "브라우저", "OSC": "오실", "FILTER": "필터", "MATRIX": "매트릭스",
    "ARP": "아르페지오", "FX 1": "이펙트 1", "FX 2": "이펙트 2", "COMMON": "공통", "REMOTE": "리모트",
    "CONFIG": "설정",
    # 파트 줄과 공통 단추
    "LOAD": "불러오기", "SAVE": "저장", "DIRECT": "다이렉트", "LIVE": "라이브", "OK": "확인",
    "DON'T SHOW AGAIN": "다시 보지 않기", "CATEGORY": "카테고리", "CUTOFF LINK": "컷오프 연동",
    "FILTER LINK": "필터 연동", "CLOCK": "클럭", "HOLD": "홀드", "STEP": "스텝", "LENGTH": "길이",
    "VELOCITY": "벨로시티", "CLASSIC": "클래식", "H-SAW": "하이퍼소", "TABLE": "테이블", "LINK": "연동",
    "DATA OVERFLOW": "데이터 넘침", "SPLIT": "분할", "PAR": "병렬", "SER 4": "직렬 4", "SER 6": "직렬 6",
    # 간편 편집
    "EASY EDIT": "간편 편집", "VOLUME": "볼륨", "OSCILLATOR": "오실레이터", "SUB OSC": "서브 오실",
    "RING MOD": "링 모듈", "RESO": "레조", "ATTACK": "어택", "DECAY": "디케이", "SUSTAIN": "서스테인",
    "RELEASE": "릴리즈", "EFFECTS": "이펙트", "SOFT KNOBS": "소프트 노브", "SOFT KNOB 1": "소프트 노브 1",
    "SOFT KNOB 2": "소프트 노브 2", "SOFT KNOB 3": "소프트 노브 3", "DELAY SEND": "딜레이 센드",
    "REVERB SEND": "리버브 센드", "CHORUS MIX": "코러스 믹스",
    # 필터
    "OSC VOL": "오실 볼륨", "SATURATION": "새추레이션", "ROUTING": "라우팅",
    "KEYBASE": "키 기준", "VEL": "벨로", "FILTER BALANCE": "필터 밸런스", "ANALOG MODE": "아날로그 모드", "PAN": "팬", "DELAY": "딜레이", "REVERB": "리버브",
    "FILTER 1": "필터 1", "FILTER 2": "필터 2", "AMPLIFIER": "앰프", "AMPLIFIER ENVELOPE": "앰프 엔벨로프",
    "FILTER COMMON": "필터 공통", "FILTER/AUX ENVELOPES": "필터/보조 엔벨로프",
    "LOWPASS": "로우패스", "HIGHPASS": "하이패스", "BANDPASS": "밴드패스", "BANDSTOP": "밴드스톱",
    "LOWPASS 1": "로우패스 1", "LOWPASS 2": "로우패스 2", "LOWPASS 3": "로우패스 3", "LOWPASS 4": "로우패스 4",
    "FILTER IS DISABLED": "필터 꺼짐",
    # LFO
    "MONO": "모노", "KEY FLW": "키 추종", "ENV": "엔벨", "TRG PHASE": "트리거 위상", "MODE": "모드", "CONTOUR": "컨투어",
    "ASSIGN": "할당", "FADE IN": "페이드 인", "OSC 1": "오실 1", "OSC 2": "오실 2", "OSC 3": "오실 3",
    "FILTER GAIN": "필터 게인", "FM-AMT": "FM 양", "RESO 1+2": "레조 1+2", "SHAPE 1+2": "셰이프 1+2",
    "PW 1+2": "펄스폭 1+2", "LFO 1": "LFO 1", "LFO MODULATION 1": "LFO 모듈레이션 1",
    "LFO MODULATION 2": "LFO 모듈레이션 2", "LFO MODULATION 3": "LFO 모듈레이션 3",
    # 매트릭스
    "SOURCE": "소스", "SLOT 1": "슬롯 1", "SLOT 2": "슬롯 2", "SLOT 3": "슬롯 3", "SLOT 4": "슬롯 4",
    "SLOT 5": "슬롯 5", "SLOT 6": "슬롯 6",
    # 공통
    "COMMON PARAMETERS": "공통 파라미터", "OUTPUT": "출력", "SURROUND BALANCE": "서라운드 밸런스",
    "SMOOTH MODE": "스무스 모드", "PART DETUNE": "파트 디튠", "MAIN OUT": "메인 출력", "TRANSPOSE": "트랜스포즈",
    "KEY MODE": "키 모드", "SECOND OUT": "보조 출력", "PITCH BENDER": "피치 벤더", "BENDER DOWN": "벤더 아래",
    "BENDER UP": "벤더 위", "BENDER SCALE": "벤더 스케일", "CATEGORY 1": "카테고리 1", "CATEGORY 2": "카테고리 2",
    "DESTINATION 1": "대상 1", "DESTINATION 2": "대상 2", "DESTINATION 3": "대상 3",
    "NAME 1": "이름 1", "NAME 2": "이름 2", "NAME 3": "이름 3", "BENDER": "벤더",
    # 오실레이터
    "SEMI": "반음", "TONE": "톤", "DETUNE": "디튠", "ENV>OSC 2": "엔벨>오실 2", "PORTA": "포르타",
    "PHASE INIT": "초기 위상", "VEL>PW": "벨로>PW",
    "UNISON": "유니즌", "SYNC 1>2": "싱크 1>2", "SYNC AMT": "싱크 양", "VEL>SYNC": "벨로>싱크", "ENV>SYNC": "엔벨>싱크", "FM MODE": "FM 모드", "OSC1/2 BALANCE": "오실 1/2 밸런스",
    "OSC MODE": "오실 모드", "SEMITONE": "반음", "COLOR": "컬러", "NOISE": "노이즈", "RING MODULATOR": "링 모듈레이터",
    "UNISONO MODE": "유니즌 모드", "INTENSITY": "강도", "PAN SPRD": "팬 확산", "LFO PHS": "LFO 위상",
    "OSCILLATOR 1": "오실레이터 1", "OSCILLATOR 2": "오실레이터 2", "OSCILLATOR 3": "오실레이터 3",
    "OSCILLATOR COMMON": "오실레이터 공통", "MIXER": "믹서", "PUNCH": "펀치", "SYNC": "싱크",
    "F-SHIFT": "F-시프트", "F-SPREAD": "F-확산", "INTERPOL": "보간", "FORMANT-SHIFT INTERPOLATION": "포먼트 시프트 보간",
    "INTERPOLATION": "보간", "CLASSIC DCO": "클래식 DCO", "HYPER SAW": "하이퍼소", "HYPERSAW": "하이퍼소",
    "WAVETABLE": "웨이브테이블", "WAVE TABLE": "웨이브테이블", "PULSE WIDTH": "펄스폭", "SUB OSC.": "서브 오실",
    # 아르페지에이터
    "PATTERN": "패턴", "OCT RANGE": "옥타브 범위", "RESOLUTION": "해상도", "NOTE LENGTH": "노트 길이",
    "SWING": "스윙", "RANDOMIZE": "무작위", "ARPEGGIATOR SETTINGS": "아르페지에이터 설정",
    "PATTERN EDITOR": "패턴 편집기",
    "TO CREATE YOUR OWN ARPEGGIATOR PATTERN SWITCH \"PATTERN MODE\" TO \"USER\" FIRST":
        "직접 패턴을 만들려면 먼저 \"PATTERN MODE\"를 \"USER\"로 바꾸세요",
    # 이펙트
    "TYPE": "종류", "TUNE": "튠", "DEPTH": "깊이", "QUALITY": "품질", "HI CUT": "고역 컷", "FREQ": "주파수",
    "STAGES": "단수", "SPREAD": "확산", "FB": "피드백", "RATE": "속도", "SHAPE": "셰이프", "INPUT": "입력",
    "ATOMIZER": "아토마이저", "STEREO PHASE": "스테레오 위상", "HI": "고역", "MID": "중역", "LOW": "저역",
    "LEVEL": "레벨", "GAIN": "게인", "TIME": "시간", "FEEDBACK": "피드백", "PREDELAY": "프리딜레이",
    "DAMPING": "댐핑", "MODULATOR": "모듈레이터", "CARRIER": "캐리어", "SOURCE BALANCE": "소스 밸런스",
    "BANDS": "밴드 수", "SPECTRAL BALANCE": "스펙트럼 밸런스", "OFFSET": "오프셋", "CENTER": "중심",
    "X-OVER": "크로스오버", "AMOUNT": "양", "MICROPHONES": "마이크", "SLOW": "느림", "FAST": "빠름",
    "LOW/HIGH ANGLE": "저역/고역 각도", "DISTANCE": "거리", "CUTOFF": "컷오프", "DRIVE": "드라이브",
    "TREBLE BOOST": "고역 부스트", "STEREO": "스테레오", "RESONANCE": "레조넌스", "CHARACTER": "캐릭터",
    "POLES": "폴 수", "SLOPE": "슬로프", "VOWEL RESONANCE": "모음 레조넌스", "FILTER TYPE": "필터 종류",
    "CENTER FREQ": "중심 주파수", "BANDWIDTH": "대역폭", "MODULATION": "모듈레이션", "RATIO": "비율",
    "CLOCK LEFT": "클럭 왼쪽", "CLOCK RIGHT": "클럭 오른쪽", "CHARACTERS": "캐릭터", "CHORUS": "코러스",
    "DISTORTION": "디스토션", "ENV FOLLOWER": "엔벨 팔로워", "PHASER": "페이저", "FILTER BANK": "필터 뱅크",
    "VOCODER": "보코더",
    # 리모트
    "TEMPLATE NAME": "템플릿 이름", "MIDI CHANNEL BEHAVIOUR": "MIDI 채널 동작", "KNOB NAME": "노브 이름",
    "MIDI STRING": "MIDI 문자열", "OSC BAL": "오실 밸런스", "ENVAMT": "엔벨 양", "FILTER BAL": "필터 밸런스",
    "WAVE SEL": "웨이브 선택", "FM AMT": "FM 양", "CUTOFF 2": "컷오프 2", "SEND": "센드", "NOISE VOL": "노이즈 볼륨",
    "VALUE 1": "값 1", "VALUE 2": "값 2", "VALUE 3": "값 3",
    # 설정, 시작 화면
    "INPUT/OUTPUT CONFIGURATION": "입출력 설정", "USB AUDIO MODE": "USB 오디오 모드",
    "SURROUND OUTPUT": "서라운드 출력", "INFO": "정보", "SYNCING MEMORY WITH VIRUS": "Virus와 메모리 맞추는 중", "TOTAL INTEGRATION STATUS PAGE": "토탈 인테그레이션 상태",
    "VIRUS CONTROL DIAGNOSTICS": "Virus Control 진단",
}


# OCR이 못 읽는 작은 글자 (밝기로 잰 칸): 이미지, 폭, 높이, x, y, w, h, 영어, 맞춤
MANUAL = [("BG_PR_4_Channels.png", 192, 426, 34, y, 18, 7, "PAN", "r") for y in (70, 174, 278, 382)] + \
         [("BG_PR_4_Channels.png", 192, 426, 14, y, 38, 7, "VOLUME", "r") for y in (87, 191, 295, 399)]


def parse_boxes(s):
    return [tuple(float(v) for v in b.split(",")) for b in s.split(";") if b]


def union(boxes):
    x0 = min(b[0] for b in boxes); y0 = min(b[1] for b in boxes)
    x1 = max(b[0] + b[2] for b in boxes); y1 = max(b[1] + b[3] for b in boxes)
    return (x0, y0, x1 - x0, y1 - y0)


def main():
    rows = defaultdict(list)  # 이미지 -> [(영어, 칸)]
    size = {}
    missing = defaultdict(int)
    for line in open(sys.argv[1], encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) < 10:
            continue
        img, W, H = f[0], int(f[1]), int(f[2])
        size[img] = (W, H)
        text, words = f[8].strip(), parse_boxes(f[9])
        if text in SPLIT and len(words) == sum(n for _, n in SPLIT[text]):
            i = 0
            for en, n in SPLIT[text]:
                rows[img].append([en, union(words[i:i + n])])
                i += n
            continue
        en = FIX.get(text, text)
        if en is None:
            continue
        # 앞뒤에 붙은 기호(- • /)는 칸에서도 뺀다
        toks = text.split(" ")
        if len(toks) == len(words) and len(toks) > 1:
            while len(toks) > 1 and toks[0] in ("-", "•", "/"):
                toks, words = toks[1:], words[1:]
            while len(toks) > 1 and toks[-1] in ("-", "•", "/"):
                toks, words = toks[:-1], words[:-1]
        rows[img].append([en, union(words) if words else tuple(float(v) for v in f[3:7])])

    for img in sorted(rows):
        items = rows[img]
        # 위아래 두 줄 라벨: 가운데가 맞고 사이가 좁으며 합친 말이 표에 있을 때
        used = set()
        for a in range(len(items)):
            for b in range(len(items)):
                if a == b or a in used or b in used:
                    continue
                (ea, ra), (eb, rb) = items[a][:2], items[b][:2]
                key = ea + " " + eb
                if key not in STACK:
                    continue
                if abs((ra[0] + ra[2] / 2) - (rb[0] + rb[2] / 2)) < 6 and -4 <= rb[1] - (ra[1] + ra[3]) < 6 and rb[1] > ra[1] + ra[3] / 2:
                    items[a] = [key, union([ra, rb]), True]
                    used.add(b)
        W, H = size[img]
        for i, it in enumerate(items):
            if i in used:
                continue
            en, r = it[0], it[1]
            ko = STACK.get(en) if len(it) > 2 else KO.get(en)
            if ko is None:
                if any(c.isalpha() for c in en) and not en.isdigit():
                    missing[en] += 1
                continue
            print("\t".join([img, str(W), str(H)] + ["%.1f" % v for v in r] + [en, ko.replace("\n", "\\n"), "c"]))
    for img, W, H, x, y, w, h, en, align in MANUAL:
        print("\t".join([img, str(W), str(H)] + ["%.1f" % v for v in (x, y, w, h)] + [en, KO[en], align]))
    for en, n in sorted(missing.items()):
        print("missing\t%d\t%s" % (n, en), file=sys.stderr)


main()
