// au_mcp.mm - au-mcp: Claude Code / Codex가 설치된 Audio Unit(Sylenth1, Drumazon, Apple 이펙트 등)을
// 창 없이 띄워 파라미터를 바꾸고, 노트를 넣어 WAV로 렌더하고, .aupreset으로 저장하게 하는 MCP 서버
//
// 구조: MCP는 표준 입출력의 줄 단위 JSON-RPC 2.0. 악기 하나와 이펙트 체인을 "rack"이라 부르고,
// rack마다 같은 실행 파일을 --worker로 띄운 작업 프로세스가 하나씩 맡는다. Intel 전용 플러그인(예: Drumazon)은
// arch -x86_64로(Rosetta) 띄우고 나머지는 네이티브로 띄운다. 그래서 이 바이너리는 arm64+x86_64 universal로 빌드한다.
// 플러그인 창은 열지 않는다: 오래된 플러그인은 그림 그리는 코드에서 죽는 일이 많은데(Drumazon이 Logic에서 그랬다)
// 소리 엔진은 멀쩡하다.
//
// 등록: claude mcp add au -- "/Applications/Virus Standalone.app/Contents/Helpers/au-mcp"
#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <unistd.h>
#include <vector>

#ifndef VS_VERSION
#define VS_VERSION "0.0.0"
#endif

// ---- 공용 도우미 ----

static NSString *fourcc(OSType t)
{
    char c[5] = {(char)(t >> 24), (char)(t >> 16), (char)(t >> 8), (char)t, 0};
    for (int i = 0; i < 4; i++)
        if (c[i] < 32 || c[i] > 126)
            c[i] = '?';
    return [NSString stringWithUTF8String:c];
}

static BOOL parseFourcc(NSString *s, OSType *out)
{
    NSData *d = [s dataUsingEncoding:NSMacOSRomanStringEncoding];
    if (d.length != 4)
        return NO;
    const unsigned char *b = (const unsigned char *)d.bytes;
    *out = ((OSType)b[0] << 24) | ((OSType)b[1] << 16) | ((OSType)b[2] << 8) | b[3];
    return YES;
}

// "aumu:D4M2:d16g" -> 설명
static BOOL parseCode(NSString *code, AudioComponentDescription *d)
{
    NSArray *p = [code componentsSeparatedByString:@":"];
    if (p.count != 3)
        return NO;
    memset(d, 0, sizeof(*d));
    return parseFourcc(p[0], &d->componentType) && parseFourcc(p[1], &d->componentSubType) &&
           parseFourcc(p[2], &d->componentManufacturer);
}

static NSString *codeOf(const AudioComponentDescription &d)
{
    return [NSString stringWithFormat:@"%@:%@:%@", fourcc(d.componentType), fourcc(d.componentSubType),
                                      fourcc(d.componentManufacturer)];
}

// 실수는 유효숫자 6자리로 줄인다 (모델에게 긴 꼬리는 토큰 낭비)
static id tidy(id v)
{
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:[v count]];
        [v enumerateKeysAndObjectsUsingBlock:^(id k, id x, BOOL *) { d[k] = tidy(x); }];
        return d;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:[v count]];
        for (id x in v)
            [a addObject:tidy(x)];
        return a;
    }
    if ([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID()) {
        const double d = [v doubleValue];
        if (std::isfinite(d) && d != std::floor(d))
            return [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.6g", d]
                                                     locale:@{NSLocaleDecimalSeparator: @"."}];
        if (!std::isfinite(d))
            return NSNull.null;
    }
    return v;
}

static NSData *jsonLine(id obj)
{
    NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:tidy(obj) options:NSJSONWritingWithoutEscapingSlashes
                                                          error:nil] mutableCopy];
    [d appendBytes:"\n" length:1];
    return d;
}

static BOOL numArg(NSDictionary *a, NSString *key, double *out)
{
    id v = a[key];
    if ([v isKindOfClass:NSNumber.class]) {
        *out = [v doubleValue];
        return YES;
    }
    if ([v isKindOfClass:NSString.class]) {
        NSScanner *sc = [NSScanner scannerWithString:v];
        double d;
        if ([sc scanDouble:&d] && sc.isAtEnd) {
            *out = d;
            return YES;
        }
    }
    return NO;
}

static NSArray *listComponents(void)
{
    NSMutableArray *out = [NSMutableArray array];
    const OSType types[] = {kAudioUnitType_MusicDevice, kAudioUnitType_Effect, kAudioUnitType_MusicEffect};
    for (OSType t : types) {
        AudioComponentDescription want = {t, 0, 0, 0, 0};
        AudioComponent c = NULL;
        while ((c = AudioComponentFindNext(c, &want))) {
            AudioComponentDescription d;
            AudioComponentGetDescription(c, &d);
            CFStringRef name = NULL;
            AudioComponentCopyName(c, &name);
            UInt32 ver = 0;
            AudioComponentGetVersion(c, &ver);
            [out addObject:@{@"name": name ? (__bridge_transfer NSString *)name : @"?", @"code": codeOf(d),
                             @"kind": t == kAudioUnitType_MusicDevice ? @"instrument" : @"effect",
                             @"version": [NSString stringWithFormat:@"%u.%u.%u", ver >> 16, (ver >> 8) & 0xff, ver & 0xff]}];
        }
    }
    return out;
}

// ================= 작업 프로세스 (rack 하나) =================

namespace worker {

struct Slot {
    AudioUnit au = NULL;
    NSString *name;
    NSString *code;
};

static std::vector<Slot> slots;
static double sampleRate = 48000;
static double tempo = 120;
static Float64 sampleTime = 0;
static Boolean playing = false;
static const UInt32 kSlice = 512;

static OSStatus beatAndTempo(void *, Float64 *beat, Float64 *bpm)
{
    if (beat)
        *beat = sampleTime / sampleRate * tempo / 60.0;
    if (bpm)
        *bpm = tempo;
    return noErr;
}

static OSStatus musicalTime(void *, UInt32 *deltaNext, Float32 *num, UInt32 *den, Float64 *downbeat)
{
    const double b = sampleTime / sampleRate * tempo / 60.0;
    if (deltaNext)
        *deltaNext = 0;
    if (num)
        *num = 4;
    if (den)
        *den = 4;
    if (downbeat)
        *downbeat = std::floor(b / 4) * 4;
    return noErr;
}

static OSStatus transport2(void *, Boolean *isPlaying, Boolean *isRecording, Boolean *changed, Float64 *cur,
                           Boolean *cycling, Float64 *cs, Float64 *ce)
{
    if (isPlaying)
        *isPlaying = playing;
    if (isRecording)
        *isRecording = false;
    if (changed)
        *changed = false;
    if (cur)
        *cur = sampleTime;
    if (cycling)
        *cycling = false;
    if (cs)
        *cs = 0;
    if (ce)
        *ce = 0;
    return noErr;
}

static OSStatus transport1(void *u, Boolean *p, Boolean *c, Float64 *s, Boolean *cy, Float64 *cs, Float64 *ce)
{
    return transport2(u, p, NULL, c, s, cy, cs, ce);
}

// 이펙트의 입력은 바로 앞 슬롯의 출력을 당겨 온다
static OSStatus pullUpstream(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32,
                             UInt32 frames, AudioBufferList *io)
{
    const size_t i = (size_t)(intptr_t)ref;
    if (i == 0 || i > slots.size())
        return kAudioUnitErr_NoConnection;
    return AudioUnitRender(slots[i - 1].au, flags, ts, 0, frames, io);
}

static AudioStreamBasicDescription floatFormat(void)
{
    AudioStreamBasicDescription f = {};
    f.mSampleRate = sampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved;
    f.mBytesPerPacket = 4;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = 4;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 32;
    return f;
}

static NSString *err(NSString *what, OSStatus st) { return [NSString stringWithFormat:@"%@ failed (%d)", what, (int)st]; }

static NSString *openSlot(NSString *code, size_t index)
{
    AudioComponentDescription d;
    if (!parseCode(code, &d))
        return [NSString stringWithFormat:@"bad code %@", code];
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    if (!c)
        return [NSString stringWithFormat:@"%@ is not installed for this architecture", code];
    Slot s;
    s.code = code;
    CFStringRef name = NULL;
    AudioComponentCopyName(c, &name);
    s.name = name ? (__bridge_transfer NSString *)name : code;
    OSStatus st = AudioComponentInstanceNew(c, &s.au);
    if (st)
        return err([NSString stringWithFormat:@"opening %@", s.name], st);
    UInt32 maxF = kSlice, one = 1;
    AudioUnitSetProperty(s.au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxF, sizeof(maxF));
    AudioUnitSetProperty(s.au, kAudioUnitProperty_OfflineRender, kAudioUnitScope_Global, 0, &one, sizeof(one));
    HostCallbackInfo cb = {};
    cb.beatAndTempoProc = beatAndTempo;
    cb.musicalTimeLocationProc = musicalTime;
    cb.transportStateProc = transport1;
    cb.transportStateProc2 = transport2;
    AudioUnitSetProperty(s.au, kAudioUnitProperty_HostCallbacks, kAudioUnitScope_Global, 0, &cb, sizeof(cb));
    AudioStreamBasicDescription f = floatFormat();
    st = AudioUnitSetProperty(s.au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof(f));
    if (st)
        return err([NSString stringWithFormat:@"setting the stereo output format of %@", s.name], st);
    if (index > 0) {
        st = AudioUnitSetProperty(s.au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof(f));
        if (st)
            return err([NSString stringWithFormat:@"setting the stereo input format of %@", s.name], st);
        AURenderCallbackStruct rc = {pullUpstream, (void *)(intptr_t)index};
        AudioUnitSetProperty(s.au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &rc, sizeof(rc));
    }
    st = AudioUnitInitialize(s.au);
    if (st)
        return err([NSString stringWithFormat:@"initializing %@", s.name], st);
    slots.push_back(s);
    return nil;
}

static NSString *cfName(const AudioUnitParameterInfo &info)
{
    if ((info.flags & kAudioUnitParameterFlag_HasCFNameString) && info.cfNameString) {
        NSString *n = [(__bridge NSString *)info.cfNameString copy];
        if (info.flags & kAudioUnitParameterFlag_CFNameRelease)
            CFRelease(info.cfNameString);
        return n;
    }
    return [NSString stringWithUTF8String:info.name];
}

static NSString *unitName(AudioUnitParameterUnit u)
{
    switch (u) {
    case kAudioUnitParameterUnit_Boolean: return @"bool";
    case kAudioUnitParameterUnit_Indexed: return @"indexed";
    case kAudioUnitParameterUnit_Percent: return @"%";
    case kAudioUnitParameterUnit_Seconds: return @"s";
    case kAudioUnitParameterUnit_Milliseconds: return @"ms";
    case kAudioUnitParameterUnit_Hertz: return @"Hz";
    case kAudioUnitParameterUnit_Decibels: return @"dB";
    case kAudioUnitParameterUnit_Cents: return @"cents";
    case kAudioUnitParameterUnit_RelativeSemiTones: return @"semitones";
    case kAudioUnitParameterUnit_MIDINoteNumber: return @"note";
    case kAudioUnitParameterUnit_Pan: return @"pan";
    case kAudioUnitParameterUnit_Ratio: return @"ratio";
    case kAudioUnitParameterUnit_LinearGain: return @"gain";
    case kAudioUnitParameterUnit_BPM: return @"bpm";
    case kAudioUnitParameterUnit_Beats: return @"beats";
    default: return @"";
    }
}

static NSString *valueText(AudioUnit au, AudioUnitParameterID pid, AudioUnitParameterValue v)
{
    AudioUnitParameterStringFromValue s = {pid, &v, NULL};
    UInt32 sz = sizeof(s);
    if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterStringFromValue, kAudioUnitScope_Global, 0, &s, &sz) == noErr &&
        s.outString)
        return (__bridge_transfer NSString *)s.outString;
    return nil;
}

static NSArray *valueStrings(AudioUnit au, AudioUnitParameterID pid)
{
    CFArrayRef a = NULL;
    UInt32 sz = sizeof(a);
    if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterValueStrings, kAudioUnitScope_Global, pid, &a, &sz) ==
            noErr &&
        a)
        return (__bridge_transfer NSArray *)a;
    return nil;
}

static std::vector<AudioUnitParameterID> paramIds(AudioUnit au)
{
    UInt32 sz = 0;
    if (AudioUnitGetPropertyInfo(au, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &sz, NULL) || !sz)
        return {};
    std::vector<AudioUnitParameterID> ids(sz / sizeof(AudioUnitParameterID));
    AudioUnitGetProperty(au, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, ids.data(), &sz);
    return ids;
}

static NSDictionary *describeParam(AudioUnit au, AudioUnitParameterID pid, BOOL withChoices)
{
    AudioUnitParameterInfo info = {};
    UInt32 sz = sizeof(info);
    if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, pid, &info, &sz))
        return nil;
    AudioUnitParameterValue v = 0;
    AudioUnitGetParameter(au, pid, kAudioUnitScope_Global, 0, &v);
    NSMutableDictionary *d = [@{@"id": @(pid), @"name": cfName(info), @"value": @(v), @"min": @(info.minValue),
                                @"max": @(info.maxValue), @"default": @(info.defaultValue)} mutableCopy];
    NSString *u = unitName(info.unit);
    if (u.length)
        d[@"unit"] = u;
    NSString *t = valueText(au, pid, v);
    NSArray *choices = info.unit == kAudioUnitParameterUnit_Indexed ? valueStrings(au, pid) : nil;
    if (!t && choices) {
        const long i = lround(v - info.minValue);
        if (i >= 0 && i < (long)choices.count)
            t = choices[i];
    }
    if (t)
        d[@"text"] = t;
    if (withChoices && choices.count)
        d[@"choices"] = choices;
    return d;
}

// 이름(대소문자 무시)으로 찾는다: 정확히 같은 이름이 먼저, 아니면 유일하게 포함하는 이름
static BOOL findParam(AudioUnit au, id key, AudioUnitParameterID *out, NSString **error)
{
    if ([key isKindOfClass:NSNumber.class]) {
        *out = (AudioUnitParameterID)[key unsignedIntValue];
        return YES;
    }
    NSString *want = [[key description] lowercaseString];
    NSMutableArray *partial = [NSMutableArray array];
    for (AudioUnitParameterID pid : paramIds(au)) {
        AudioUnitParameterInfo info = {};
        UInt32 sz = sizeof(info);
        if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, pid, &info, &sz))
            continue;
        NSString *n = [cfName(info) lowercaseString];
        if ([n isEqualToString:want]) {
            *out = pid;
            return YES;
        }
        if ([n containsString:want])
            [partial addObject:@[@(pid), n]];
    }
    if (partial.count == 1) {
        *out = [partial[0][0] unsignedIntValue];
        return YES;
    }
    *error = partial.count ? [NSString stringWithFormat:@"parameter \"%@\" is ambiguous (%lu matches); use its id",
                                                        key, (unsigned long)partial.count]
                           : [NSString stringWithFormat:@"no parameter named \"%@\"", key];
    return NO;
}

static NSString *setOne(NSDictionary *c, NSDictionary **applied)
{
    const NSInteger si = [c[@"slot"] integerValue];
    if (si < 0 || si >= (NSInteger)slots.size())
        return [NSString stringWithFormat:@"no slot %ld", (long)si];
    AudioUnit au = slots[si].au;
    AudioUnitParameterID pid;
    NSString *e = nil;
    if (!findParam(au, c[@"param"], &pid, &e))
        return e;
    AudioUnitParameterInfo info = {};
    UInt32 sz = sizeof(info);
    if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, pid, &info, &sz))
        return [NSString stringWithFormat:@"no parameter %u", pid];
    double v;
    if (numArg(c, @"value", &v)) {
    } else if ([c[@"text"] isKindOfClass:NSString.class]) {
        NSString *t = c[@"text"];
        BOOL ok = NO;
        NSArray *choices = valueStrings(au, pid);
        for (NSUInteger i = 0; i < choices.count; i++)
            if ([choices[i] caseInsensitiveCompare:t] == NSOrderedSame) {
                v = info.minValue + i;
                ok = YES;
                break;
            }
        if (!ok) {
            AudioUnitParameterValueFromString s = {pid, (__bridge CFStringRef)t, 0};
            UInt32 ssz = sizeof(s);
            if (AudioUnitGetProperty(au, kAudioUnitProperty_ParameterValueFromString, kAudioUnitScope_Global, 0, &s,
                                     &ssz) == noErr) {
                v = s.outValue;
                ok = YES;
            }
        }
        if (!ok) {
            NSScanner *sc = [NSScanner scannerWithString:t];
            ok = [sc scanDouble:&v];
        }
        if (!ok)
            return [NSString stringWithFormat:@"cannot read \"%@\" as a value of %@", t, cfName(info)];
    } else if (numArg(c, @"normalized", &v)) {
        v = info.minValue + std::clamp(v, 0.0, 1.0) * (info.maxValue - info.minValue);
    } else
        return @"give value, text or normalized";
    v = std::clamp(v, (double)info.minValue, (double)info.maxValue);
    OSStatus st = AudioUnitSetParameter(au, pid, kAudioUnitScope_Global, 0, (AudioUnitParameterValue)v, 0);
    if (st)
        return err(@"setting the parameter", st);
    // 창을 가진 호스트처럼 리스너에게도 알린다 (몇몇 플러그인은 이걸로 내부 상태를 맞춘다)
    AudioUnitParameter p = {au, pid, kAudioUnitScope_Global, 0};
    AUParameterListenerNotify(NULL, NULL, &p);
    *applied = describeParam(au, pid, NO);
    return nil;
}

static NSString *presetDir(const Slot &s)
{
    NSArray *p = [s.name componentsSeparatedByString:@": "];
    NSString *manu = p.count > 1 ? p[0] : @"Unknown";
    NSString *plug = p.count > 1 ? p[1] : s.name;
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Audio/Presets"]
        stringByAppendingPathComponent:[manu stringByAppendingPathComponent:plug]];
}

static NSDictionary *slotInfo(size_t i)
{
    return @{@"slot": @(i), @"name": slots[i].name, @"code": slots[i].code,
             @"parameters": @(paramIds(slots[i].au).size())};
}

struct Ev {
    Float64 sample;
    UInt8 status, d1, d2;
};

static void writeWav(NSString *path, const std::vector<float> &L, const std::vector<float> &R, NSString **error)
{
    AudioStreamBasicDescription file = {};
    file.mSampleRate = sampleRate;
    file.mFormatID = kAudioFormatLinearPCM;
    file.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    file.mChannelsPerFrame = 2;
    file.mBitsPerChannel = 24;
    file.mBytesPerFrame = 6;
    file.mBytesPerPacket = 6;
    file.mFramesPerPacket = 1;
    ExtAudioFileRef f = NULL;
    OSStatus st = ExtAudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], kAudioFileWAVEType, &file,
                                            NULL, kAudioFileFlags_EraseFile, &f);
    if (st) {
        *error = err(@"creating the WAV file", st);
        return;
    }
    AudioStreamBasicDescription client = floatFormat();
    ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof(client), &client);
    const size_t n = L.size();
    for (size_t off = 0; off < n; off += 8192) {
        const UInt32 k = (UInt32)std::min<size_t>(8192, n - off);
        struct {
            AudioBufferList l;
            AudioBuffer extra;
        } b;
        b.l.mNumberBuffers = 2;
        b.l.mBuffers[0] = {1, k * 4, (void *)(L.data() + off)};
        b.l.mBuffers[1] = {1, k * 4, (void *)(R.data() + off)};
        st = ExtAudioFileWrite(f, k, &b.l);
        if (st) {
            *error = err(@"writing the WAV file", st);
            break;
        }
    }
    ExtAudioFileDispose(f);
}

static id handle(NSString *cmd, NSDictionary *a, NSString **error)
{
    if ([cmd isEqualToString:@"list"])
        return listComponents();
    if ([cmd isEqualToString:@"open"]) {
        double sr;
        if (numArg(a, @"sample_rate", &sr) && sr >= 8000)
            sampleRate = sr;
        NSMutableArray *codes = [NSMutableArray arrayWithObject:a[@"instrument"]];
        [codes addObjectsFromArray:a[@"effects"] ?: @[]];
        for (NSUInteger i = 0; i < codes.count; i++)
            if ((*error = openSlot(codes[i], i)))
                return nil;
        NSMutableArray *info = [NSMutableArray array];
        for (size_t i = 0; i < slots.size(); i++)
            [info addObject:slotInfo(i)];
        return @{@"slots": info, @"sample_rate": @(sampleRate)};
    }
    if ([cmd isEqualToString:@"params"]) {
        const NSInteger si = [a[@"slot"] integerValue];
        if (si < 0 || si >= (NSInteger)slots.size()) {
            *error = @"no such slot";
            return nil;
        }
        NSString *filter = [a[@"filter"] lowercaseString];
        double lim = 400;
        numArg(a, @"limit", &lim);
        NSMutableArray *out = [NSMutableArray array];
        NSUInteger total = 0;
        for (AudioUnitParameterID pid : paramIds(slots[si].au)) {
            NSDictionary *d = describeParam(slots[si].au, pid, filter.length > 0);
            if (!d || (filter.length && ![[d[@"name"] lowercaseString] containsString:filter]))
                continue;
            total++;
            if (out.count < (NSUInteger)lim)
                [out addObject:d];
        }
        return @{@"slot": slotInfo(si), @"total": @(total), @"params": out};
    }
    if ([cmd isEqualToString:@"set"]) {
        NSMutableArray *applied = [NSMutableArray array], *errors = [NSMutableArray array];
        for (NSDictionary *c in a[@"changes"]) {
            NSDictionary *ap = nil;
            NSString *e = setOne(c, &ap);
            if (e)
                [errors addObject:@{@"change": c, @"error": e}];
            else
                [applied addObject:ap];
        }
        return errors.count ? @{@"applied": applied, @"errors": errors} : @{@"applied": applied};
    }
    if ([cmd isEqualToString:@"presets"] || [cmd isEqualToString:@"load_preset"] ||
        [cmd isEqualToString:@"save_preset"]) {
        const NSInteger si = [a[@"slot"] integerValue];
        if (si < 0 || si >= (NSInteger)slots.size()) {
            *error = @"no such slot";
            return nil;
        }
        Slot &s = slots[si];
        CFArrayRef fp = NULL;
        UInt32 sz = sizeof(fp);
        AudioUnitGetProperty(s.au, kAudioUnitProperty_FactoryPresets, kAudioUnitScope_Global, 0, &fp, &sz);
        NSArray *factory = fp ? (__bridge_transfer NSArray *)fp : @[];
        NSString *dir = presetDir(s);
        if ([cmd isEqualToString:@"presets"]) {
            NSMutableArray *names = [NSMutableArray array];
            for (NSUInteger i = 0; i < factory.count; i++) {
                const AUPreset *p = (const AUPreset *)(__bridge void *)factory[i];
                [names addObject:@{@"index": @(i), @"name": (__bridge NSString *)p->presetName}];
            }
            NSMutableArray *user = [NSMutableArray array];
            for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
                if ([f.pathExtension isEqualToString:@"aupreset"])
                    [user addObject:[dir stringByAppendingPathComponent:f]];
            return @{@"factory": names, @"user_presets": user, @"user_preset_folder": dir};
        }
        if ([cmd isEqualToString:@"load_preset"]) {
            NSString *path = a[@"path"];
            if (!path.length && [a[@"name"] length]) {
                NSString *cand = [dir stringByAppendingPathComponent:[a[@"name"] stringByAppendingPathExtension:@"aupreset"]];
                if ([NSFileManager.defaultManager fileExistsAtPath:cand])
                    path = cand;
            }
            if (path.length) {
                NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:path];
                if (!plist) {
                    *error = [NSString stringWithFormat:@"cannot read %@", path];
                    return nil;
                }
                CFPropertyListRef pl = (__bridge CFPropertyListRef)plist;
                OSStatus st = AudioUnitSetProperty(s.au, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &pl, sizeof(pl));
                if (st) {
                    *error = err(@"loading the preset", st);
                    return nil;
                }
            } else {
                double idx = -1;
                if (!numArg(a, @"index", &idx) && [a[@"name"] length])
                    for (NSUInteger i = 0; i < factory.count; i++) {
                        const AUPreset *p = (const AUPreset *)(__bridge void *)factory[i];
                        if ([(__bridge NSString *)p->presetName caseInsensitiveCompare:a[@"name"]] == NSOrderedSame)
                            idx = i;
                    }
                if (idx < 0 || idx >= factory.count) {
                    *error = @"no such preset";
                    return nil;
                }
                AUPreset p = *(const AUPreset *)(__bridge void *)factory[(NSUInteger)idx];
                OSStatus st = AudioUnitSetProperty(s.au, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &p, sizeof(p));
                if (st) {
                    *error = err(@"loading the factory preset", st);
                    return nil;
                }
            }
            AUPreset cur = {};
            sz = sizeof(cur);
            NSString *name = @"";
            if (AudioUnitGetProperty(s.au, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &cur, &sz) == noErr &&
                cur.presetName) {
                name = [(__bridge NSString *)cur.presetName copy];
                CFRelease(cur.presetName);
            }
            return @{@"loaded": name};
        }
        // save_preset: ClassInfo(플러그인 전체 상태)를 .aupreset으로. 기본 폴더에 두면 Logic의 플러그인 프리셋 메뉴에 뜬다
        NSString *name = a[@"name"];
        if (!name.length) {
            *error = @"name is required";
            return nil;
        }
        AUPreset p = {-1, (__bridge CFStringRef)name};
        AudioUnitSetProperty(s.au, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0, &p, sizeof(p));
        CFPropertyListRef pl = NULL;
        sz = sizeof(pl);
        OSStatus st = AudioUnitGetProperty(s.au, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &pl, &sz);
        if (st || !pl) {
            *error = err(@"reading the plug-in state", st);
            return nil;
        }
        NSMutableDictionary *plist = [(__bridge_transfer NSDictionary *)pl mutableCopy];
        plist[@"name"] = name;
        NSString *path = [a[@"path"] length] ? a[@"path"]
                                              : [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"aupreset"]];
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES attributes:nil error:nil];
        if (![plist writeToFile:path atomically:YES]) {
            *error = [NSString stringWithFormat:@"cannot write %@", path];
            return nil;
        }
        return @{@"path": path};
    }
    if ([cmd isEqualToString:@"render"]) {
        if (slots.empty()) {
            *error = @"rack is empty";
            return nil;
        }
        double t = 120, seconds = 0, tail = 2, normDb = NAN;
        numArg(a, @"tempo", &t);
        tempo = std::clamp(t, 20.0, 999.0);
        const double spb = sampleRate * 60.0 / tempo; // 박당 샘플
        std::vector<Ev> ev;
        double lastBeat = 0;
        for (NSDictionary *n in a[@"notes"]) {
            double pitch = 60, vel = 100, start = 0, len = 1, ch = 1;
            numArg(n, @"pitch", &pitch);
            numArg(n, @"velocity", &vel);
            numArg(n, @"start_beat", &start);
            numArg(n, @"length_beats", &len);
            numArg(n, @"channel", &ch);
            const UInt8 c = (UInt8)(std::clamp((int)ch, 1, 16) - 1);
            const UInt8 p = (UInt8)std::clamp((int)lround(pitch), 0, 127);
            ev.push_back({start * spb, (UInt8)(0x90 | c), p, (UInt8)std::clamp((int)lround(vel), 1, 127)});
            ev.push_back({(start + std::max(len, 0.001)) * spb, (UInt8)(0x80 | c), p, 0});
            lastBeat = std::max(lastBeat, start + len);
        }
        for (NSDictionary *m in a[@"cc"]) {
            double beat = 0, num = 1, val = 0, ch = 1;
            numArg(m, @"beat", &beat);
            numArg(m, @"controller", &num);
            numArg(m, @"value", &val);
            numArg(m, @"channel", &ch);
            ev.push_back({beat * spb, (UInt8)(0xB0 | (std::clamp((int)ch, 1, 16) - 1)), (UInt8)std::clamp((int)num, 0, 127),
                          (UInt8)std::clamp((int)val, 0, 127)});
        }
        // 같은 시각이면 note off를 먼저 (같은 음을 다시 누를 때 새 노트가 바로 꺼지지 않게)
        std::stable_sort(ev.begin(), ev.end(), [](const Ev &x, const Ev &y) {
            if (x.sample != y.sample)
                return x.sample < y.sample;
            return (x.status & 0xF0) == 0x80 && (y.status & 0xF0) != 0x80;
        });
        double lb;
        if (numArg(a, @"length_beats", &lb))
            seconds = lb * 60.0 / tempo;
        else if (!numArg(a, @"seconds", &seconds))
            seconds = lastBeat * 60.0 / tempo;
        numArg(a, @"tail_seconds", &tail);
        numArg(a, @"normalize_db", &normDb);
        const size_t total = (size_t)std::ceil((seconds + std::max(tail, 0.0)) * sampleRate);
        if (total == 0 || total > (size_t)(sampleRate * 60 * 20)) {
            *error = @"render length must be between 0 and 20 minutes";
            return nil;
        }
        NSString *out = a[@"out"];
        if (![out isAbsolutePath] || ![out.pathExtension.lowercaseString isEqualToString:@"wav"]) {
            *error = @"out must be an absolute path ending in .wav";
            return nil;
        }
        for (auto &s : slots)
            AudioUnitReset(s.au, kAudioUnitScope_Global, 0);
        std::vector<float> L(total), R(total);
        float bl[kSlice], br[kSlice];
        struct {
            AudioBufferList l;
            AudioBuffer extra;
        } b;
        AudioUnit last = slots.back().au, inst = slots.front().au;
        const bool isInstrument = [slots.front().code hasPrefix:@"aumu"] || [slots.front().code hasPrefix:@"aumf"];
        size_t ei = 0;
        sampleTime = 0;
        // 기본은 "멈춤"으로 알린다: 내장 패턴 시퀀서가 있는 플러그인(Drumazon 등)은 호스트가 재생 중이면
        // 자기 패턴을 같이 돌려 버린다. 템포는 멈춤이어도 알려 주므로 딜레이 싱크 같은 건 그대로 맞는다.
        playing = [a[@"host_playing"] boolValue];
        for (size_t pos = 0; pos < total; pos += kSlice) {
            const UInt32 n = (UInt32)std::min<size_t>(kSlice, total - pos);
            while (ei < ev.size() && ev[ei].sample < pos + n) {
                const UInt32 off = (UInt32)std::max(0.0, ev[ei].sample - pos);
                if (isInstrument)
                    MusicDeviceMIDIEvent(inst, ev[ei].status, ev[ei].d1, ev[ei].d2, std::min(off, n - 1));
                ei++;
            }
            b.l.mNumberBuffers = 2;
            b.l.mBuffers[0] = {1, n * 4, bl};
            b.l.mBuffers[1] = {1, n * 4, br};
            AudioTimeStamp ts = {};
            ts.mSampleTime = pos;
            ts.mFlags = kAudioTimeStampSampleTimeValid;
            AudioUnitRenderActionFlags fl = 0;
            OSStatus st = AudioUnitRender(last, &fl, &ts, 0, n, &b.l);
            if (st) {
                playing = false;
                *error = err([NSString stringWithFormat:@"rendering at %.2f s", pos / sampleRate], st);
                return nil;
            }
            memcpy(L.data() + pos, b.l.mBuffers[0].mData, n * 4);
            memcpy(R.data() + pos, b.l.mBuffers[1].mData, n * 4);
            sampleTime = pos + n;
        }
        playing = false;
        double peak = 0, sum = 0;
        for (size_t i = 0; i < total; i++) {
            peak = std::max({peak, (double)std::fabs(L[i]), (double)std::fabs(R[i])});
            sum += 0.5 * (L[i] * L[i] + R[i] * R[i]);
        }
        double gain = 1;
        if (std::isfinite(normDb) && peak > 0)
            gain = std::pow(10.0, normDb / 20.0) / peak;
        else if (peak > 1)
            gain = 0.999 / peak; // 24비트 정수에 담기 전에 넘친 부분이 잘리지 않게
        if (gain != 1)
            for (size_t i = 0; i < total; i++) {
                L[i] *= gain;
                R[i] *= gain;
            }
        writeWav(out, L, R, error);
        if (*error)
            return nil;
        return @{@"out": out, @"seconds": @(total / sampleRate), @"events": @(ev.size()),
                 @"peak_dbfs_before_gain": @(peak > 0 ? 20 * std::log10(peak) : -INFINITY),
                 @"rms_dbfs_before_gain": @(sum > 0 ? 10 * std::log10(sum / total) : -INFINITY), @"gain_applied_db": @(20 * std::log10(gain))};
    }
    *error = [NSString stringWithFormat:@"unknown command %@", cmd];
    return nil;
}

static int run(void)
{
    // 플러그인이 stdout에 무엇을 찍어도 프로토콜이 깨지지 않게: 응답용 fd를 따로 빼고 1번은 stderr로 돌린다
    const int proto = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO);
    [NSApplication sharedApplication]; // AppKit을 기대하는 오래된 플러그인을 위해 (창은 열지 않는다)
    __block NSMutableData *buf = [NSMutableData data];
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        char tmp[65536];
        const ssize_t k = read(STDIN_FILENO, tmp, sizeof(tmp));
        if (k <= 0)
            exit(0);
        [buf appendBytes:tmp length:(NSUInteger)k];
        for (;;) {
            const char *base = (const char *)buf.bytes;
            const char *nl = (const char *)memchr(base, '\n', buf.length);
            if (!nl)
                break;
            NSData *line = [buf subdataWithRange:NSMakeRange(0, (NSUInteger)(nl - base))];
            [buf replaceBytesInRange:NSMakeRange(0, (NSUInteger)(nl - base) + 1) withBytes:NULL length:0];
            @autoreleasepool {
                NSDictionary *req = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
                NSString *e = nil;
                id r = [req isKindOfClass:NSDictionary.class] ? handle(req[@"cmd"], req[@"args"] ?: @{}, &e) : nil;
                if (![req isKindOfClass:NSDictionary.class])
                    e = @"bad request";
                NSData *d = jsonLine(e ? @{@"error": e} : @{@"result": r ?: @{}});
                write(proto, d.bytes, d.length);
            }
        }
    });
    dispatch_resume(src);
    CFRunLoopRun();
    return 0;
}

} // namespace worker

// ================= MCP 서버 =================

namespace server {

static NSString *const kProtocol = @"2025-06-18";

struct Rack {
    NSTask *task;
    NSFileHandle *in;
    FILE *out;
    NSString *arch;
    NSArray *slots;
};
static NSMutableDictionary<NSString *, NSValue *> *racks;
static int nextRack = 1;
static NSArray *catalogue; // [{name, code, kind, version, archs:[...]}]

static NSString *selfPath(void)
{
    char p[4096];
    uint32_t n = sizeof(p);
    return _NSGetExecutablePath(p, &n) == 0 ? [NSString stringWithUTF8String:p] : NSProcessInfo.processInfo.arguments[0];
}

static Rack *spawn(NSString *arch, NSString **error)
{
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/arch"];
    t.arguments = @[[@"-" stringByAppendingString:arch], selfPath(), @"--worker"];
    NSPipe *i = [NSPipe pipe], *o = [NSPipe pipe];
    t.standardInput = i;
    t.standardOutput = o;
    t.standardError = NSFileHandle.fileHandleWithStandardError;
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) {
        *error = [NSString stringWithFormat:@"cannot start the %@ worker: %@", arch, e.localizedDescription];
        return NULL;
    }
    Rack *r = new Rack{t, i.fileHandleForWriting, fdopen(dup(o.fileHandleForReading.fileDescriptor), "r"), arch, nil};
    return r;
}

static id call(Rack *r, NSString *cmd, NSDictionary *args, NSString **error)
{
    NSData *d = jsonLine(@{@"cmd": cmd, @"args": args ?: @{}});
    @try {
        [r->in writeData:d];
    } @catch (NSException *) {
        *error = @"the rack's worker has exited (the plug-in probably crashed); open the rack again";
        return nil;
    }
    std::vector<char> line;
    int c;
    while ((c = fgetc(r->out)) != EOF && c != '\n')
        line.push_back((char)c);
    if (c == EOF) {
        *error = @"the rack's worker has exited (the plug-in probably crashed); open the rack again";
        return nil;
    }
    NSDictionary *resp = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line.data() length:line.size()]
                                                         options:0 error:nil];
    if (resp[@"error"]) {
        *error = resp[@"error"];
        return nil;
    }
    return resp[@"result"];
}

static void closeRack(Rack *r)
{
    [r->in closeFile];
    [r->task waitUntilExit];
    fclose(r->out);
    delete r;
}

// 플러그인 목록: 네이티브와 Intel(Rosetta) 양쪽에서 등록된 것을 합친다
static NSArray *loadCatalogue(NSString **error)
{
    if (catalogue)
        return catalogue;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *by = [NSMutableDictionary dictionary];
#if defined(__arm64__)
    NSString *native = @"arm64", *other = @"x86_64";
#else
    NSString *native = @"x86_64", *other = @"arm64";
#endif
    for (NSDictionary *c in listComponents()) {
        NSMutableDictionary *m = [c mutableCopy];
        m[@"archs"] = [NSMutableArray arrayWithObject:native];
        by[c[@"code"]] = m;
    }
    NSString *e = nil;
    Rack *w = spawn(other, &e);
    NSArray *more = w ? call(w, @"list", nil, &e) : nil;
    if (w)
        closeRack(w);
    for (NSDictionary *c in more) {
        NSMutableDictionary *m = by[c[@"code"]];
        if (m)
            [m[@"archs"] addObject:other];
        else {
            m = [c mutableCopy];
            m[@"archs"] = [NSMutableArray arrayWithObject:other];
            by[c[@"code"]] = m;
        }
    }
    catalogue = [by.allValues sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
    return catalogue;
}

// 코드("aumu:D4M2:d16g") 또는 이름(대소문자 무시, 정확히 같거나 유일하게 포함)으로 찾는다
static NSDictionary *resolve(NSString *key, NSString *kind, NSString **error)
{
    NSArray *cat = loadCatalogue(error);
    for (NSDictionary *c in cat)
        if ([c[@"code"] isEqualToString:key])
            return c;
    NSMutableArray *hits = [NSMutableArray array];
    for (NSDictionary *c in cat) {
        if (kind && ![c[@"kind"] isEqualToString:kind])
            continue;
        NSString *n = c[@"name"];
        NSString *shortName = [[n componentsSeparatedByString:@": "] lastObject];
        if ([n caseInsensitiveCompare:key] == NSOrderedSame || [shortName caseInsensitiveCompare:key] == NSOrderedSame)
            return c;
        if ([n rangeOfString:key options:NSCaseInsensitiveSearch].location != NSNotFound)
            [hits addObject:c];
    }
    if (hits.count == 1)
        return hits[0];
    *error = hits.count ? [NSString stringWithFormat:@"\"%@\" matches %lu plug-ins: %@", key, (unsigned long)hits.count,
                                                     [[hits valueForKey:@"name"] componentsJoinedByString:@", "]]
                        : [NSString stringWithFormat:@"no %@ plug-in named \"%@\" (see au_list)", kind ?: @"", key];
    return nil;
}

static void send(NSDictionary *msg)
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:NSJSONWritingWithoutEscapingSlashes error:nil];
    fwrite(d.bytes, 1, d.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static NSString *pretty(id obj)
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:tidy(obj)
                                                options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys |
                                                        NSJSONWritingWithoutEscapingSlashes
                                                  error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : [obj description];
}

static NSDictionary *obj(NSDictionary *props, NSArray *required)
{
    NSMutableDictionary *s = [@{@"type": @"object", @"properties": props ?: @{}} mutableCopy];
    if (required.count)
        s[@"required"] = required;
    return s;
}

static NSDictionary *tool(NSString *name, NSString *desc, NSDictionary *schema, BOOL readOnly)
{
    return @{@"name": name, @"description": desc, @"inputSchema": schema,
             @"annotations": @{@"readOnlyHint": @(readOnly), @"destructiveHint": @NO, @"openWorldHint": @NO}};
}

static NSArray *tools(void)
{
    NSDictionary *rack = @{@"type": @"string", @"description": @"Rack id from au_rack_open."};
    NSDictionary *slot = @{@"type": @"integer", @"minimum": @0,
                           @"description": @"0 = the instrument, 1.. = the effects in the order given to au_rack_open."};
    return @[
        tool(@"au_list",
             @"List the Audio Unit plug-ins installed on this Mac (instruments and effects), native and Intel-only ones "
             @"(Intel-only plug-ins run under Rosetta in their own process). Each: name (\"Manufacturer: Plug-in\"), code "
             @"(type:subtype:manufacturer), kind, version, archs. Filter by kind and a name substring.",
             obj(@{@"kind": @{@"type": @"string", @"enum": @[@"instrument", @"effect", @"all"]},
                   @"filter": @{@"type": @"string", @"description": @"Case-insensitive substring of the name."}},
                 nil),
             YES),
        tool(@"au_rack_open",
             @"Load an instrument plug-in and an optional chain of effect plug-ins, headless (no plug-in windows), in a "
             @"worker process of the right architecture. Give names (unique substring, e.g. \"Sylenth1\", \"Drumazon\", "
             @"\"AUDistortion\") or codes from au_list. Returns the rack id and its slots. The rack keeps its sound "
             @"until au_rack_close; set parameters with au_set, load or save presets, and render notes to WAV with "
             @"au_render. Apple's effects (AUDistortion, AUNBandEQ, AUDynamicsProcessor, AUPeakLimiter, AUDelay, "
             @"AUMatrixReverb, AUHipass, AULowpass...) are always available.",
             obj(@{@"instrument": @{@"type": @"string"},
                   @"effects": @{@"type": @"array", @"items": @{@"type": @"string"}},
                   @"sample_rate": @{@"type": @"number", @"description": @"Default 48000."},
                   @"arch": @{@"type": @"string", @"enum": @[@"arm64", @"x86_64"],
                              @"description": @"Force the worker architecture. x86_64 loads an Intel-only plug-in "
                                              @"directly under Rosetta instead of through macOS's out-of-process "
                                              @"bridge (use it if the plug-in ignores notes)."}},
                 @[@"instrument"]),
             NO),
        tool(@"au_rack_close", @"Close a rack and its worker process.", obj(@{@"rack": rack}, @[@"rack"]), NO),
        tool(@"au_racks", @"List open racks and their slots.", obj(nil, nil), YES),
        tool(@"au_params",
             @"List a slot's parameters with current values: id, name, value (in the plug-in's own units), min, max, "
             @"default, unit, text (the plug-in's display string). With filter (case-insensitive substring of the name) "
             @"indexed parameters also list their choices.",
             obj(@{@"rack": rack, @"slot": slot, @"filter": @{@"type": @"string"},
                   @"limit": @{@"type": @"integer", @"description": @"Default 400."}},
                 @[@"rack", @"slot"]),
             YES),
        tool(@"au_set",
             @"Set parameters. Each change: slot, param (id, or name: exact or unique substring), and one of value (the "
             @"plug-in's own units, clamped to min..max), text (a choice name or display string the plug-in can parse) "
             @"or normalized (0..1 of the range). Returns the values as the plug-in reports them afterwards.",
             obj(@{@"rack": rack,
                   @"changes": @{@"type": @"array", @"minItems": @1,
                                 @"items": obj(@{@"slot": slot, @"param": @{@"type": @[@"integer", @"string"]},
                                                 @"value": @{@"type": @"number"}, @"text": @{@"type": @"string"},
                                                 @"normalized": @{@"type": @"number", @"minimum": @0, @"maximum": @1}},
                                               @[@"slot", @"param"])}},
                 @[@"rack", @"changes"]),
             NO),
        tool(@"au_presets",
             @"List a slot's factory presets and the .aupreset files in its user preset folder "
             @"(~/Library/Audio/Presets/<Manufacturer>/<Plug-in>, which Logic and GarageBand also show in the plug-in's "
             @"preset menu).",
             obj(@{@"rack": rack, @"slot": slot}, @[@"rack", @"slot"]), YES),
        tool(@"au_load_preset",
             @"Load a factory preset (index or name) or an .aupreset file (path, or name of one in the user preset folder).",
             obj(@{@"rack": rack, @"slot": slot, @"index": @{@"type": @"integer"}, @"name": @{@"type": @"string"},
                   @"path": @{@"type": @"string"}},
                 @[@"rack", @"slot"]),
             NO),
        tool(@"au_save_preset",
             @"Save a slot's whole state as an .aupreset (default: the user preset folder, so Logic can load the same "
             @"sound on its track from the plug-in's preset menu). Returns the path.",
             obj(@{@"rack": rack, @"slot": slot, @"name": @{@"type": @"string"},
                   @"path": @{@"type": @"string", @"description": @"Absolute .aupreset path instead of the default."}},
                 @[@"rack", @"slot", @"name"]),
             NO),
        tool(@"au_render",
             @"Play notes into the rack offline and write the chain's output as a 24-bit stereo WAV. Notes: pitch (MIDI, "
             @"60 = C3 in Logic's naming), velocity, start_beat, length_beats, channel (default 1); cc: beat, "
             @"controller, value, channel. tempo (BPM, also reported to tempo-synced plug-ins), length_beats or seconds "
             @"(default: up to the last note off), tail_seconds (default 2), normalize_db (scale the peak to this, e.g. "
             @"-1; otherwise left as is unless it would clip). The host transport is reported as stopped unless host_playing "
             @"is true: plug-ins with their own pattern sequencer (Drumazon, some arpeggiators) would otherwise play "
             @"their pattern too; tempo is reported either way. Returns peak/RMS levels.",
             obj(@{@"rack": rack, @"out": @{@"type": @"string", @"description": @"Absolute path ending in .wav."},
                   @"tempo": @{@"type": @"number"}, @"length_beats": @{@"type": @"number"},
                   @"seconds": @{@"type": @"number"}, @"tail_seconds": @{@"type": @"number"},
                   @"normalize_db": @{@"type": @"number"},
                   @"host_playing": @{@"type": @"boolean", @"description": @"Report the host transport as playing (default false)."},
                   @"notes": @{@"type": @"array",
                               @"items": obj(@{@"pitch": @{@"type": @"integer"}, @"velocity": @{@"type": @"integer"},
                                               @"start_beat": @{@"type": @"number"}, @"length_beats": @{@"type": @"number"},
                                               @"channel": @{@"type": @"integer"}},
                                             @[@"pitch", @"start_beat", @"length_beats"])},
                   @"cc": @{@"type": @"array",
                            @"items": obj(@{@"beat": @{@"type": @"number"}, @"controller": @{@"type": @"integer"},
                                            @"value": @{@"type": @"integer"}, @"channel": @{@"type": @"integer"}},
                                          @[@"beat", @"controller", @"value"])}},
                 @[@"rack", @"out"]),
             NO),
    ];
}

static Rack *rackFor(NSDictionary *a, NSString **error)
{
    NSValue *v = racks[[a[@"rack"] description] ?: @""];
    if (!v)
        *error = @"no such rack (see au_racks)";
    return v ? (Rack *)v.pointerValue : NULL;
}

static id callTool(NSString *name, NSDictionary *a, NSString **error)
{
    if ([name isEqualToString:@"au_list"]) {
        NSArray *cat = loadCatalogue(error);
        NSString *kind = a[@"kind"], *filter = a[@"filter"];
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *c in cat) {
            if (kind.length && ![kind isEqualToString:@"all"] && ![c[@"kind"] isEqualToString:kind])
                continue;
            if (filter.length && [c[@"name"] rangeOfString:filter options:NSCaseInsensitiveSearch].location == NSNotFound)
                continue;
            [out addObject:c];
        }
        return @{@"count": @(out.count), @"plugins": out};
    }
    if ([name isEqualToString:@"au_rack_open"]) {
        NSDictionary *inst = resolve([a[@"instrument"] description] ?: @"", nil, error);
        if (!inst)
            return nil;
        NSMutableArray *chain = [NSMutableArray arrayWithObject:inst];
        for (id e in a[@"effects"] ?: @[]) {
            NSDictionary *c = resolve([e description], @"effect", error);
            if (!c)
                return nil;
            [chain addObject:c];
        }
#if defined(__arm64__)
        NSString *arch = @"arm64";
#else
        NSString *arch = @"x86_64";
#endif
        for (NSDictionary *c in chain)
            if (![c[@"archs"] containsObject:arch])
                arch = [c[@"archs"] firstObject];
        // arch를 고르면 그걸로: 네이티브 호스트에서 macOS가 Intel 플러그인을 프로세스 밖(AUHostingService)으로
        // 다리 놓아 띄우면 MIDI가 안 들어가는 플러그인이 있다. x86_64로 띄우면 Rosetta 안에서 직접 로드한다.
        if ([a[@"arch"] isEqual:@"arm64"] || [a[@"arch"] isEqual:@"x86_64"])
            arch = a[@"arch"];
        for (NSDictionary *c in chain)
            if (![c[@"archs"] containsObject:arch]) {
                *error = [NSString stringWithFormat:@"%@ and %@ need different architectures; they cannot share a rack",
                                                    chain[0][@"name"], c[@"name"]];
                return nil;
            }
        Rack *r = spawn(arch, error);
        if (!r)
            return nil;
        NSMutableDictionary *args = [@{@"instrument": inst[@"code"],
                                       @"effects": [[chain subarrayWithRange:NSMakeRange(1, chain.count - 1)] valueForKey:@"code"]}
            mutableCopy];
        if (a[@"sample_rate"])
            args[@"sample_rate"] = a[@"sample_rate"];
        NSDictionary *res = call(r, @"open", args, error);
        if (!res) {
            closeRack(r);
            return nil;
        }
        r->slots = res[@"slots"];
        NSString *rid = [NSString stringWithFormat:@"r%d", nextRack++];
        racks[rid] = [NSValue valueWithPointer:r];
        return @{@"rack": rid, @"arch": arch, @"slots": res[@"slots"], @"sample_rate": res[@"sample_rate"]};
    }
    if ([name isEqualToString:@"au_racks"]) {
        NSMutableArray *out = [NSMutableArray array];
        [racks enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSValue *v, BOOL *) {
            Rack *r = (Rack *)v.pointerValue;
            [out addObject:@{@"rack": k, @"arch": r->arch, @"slots": r->slots ?: @[], @"alive": @(r->task.isRunning)}];
        }];
        return out;
    }
    Rack *r = rackFor(a, error);
    if (!r)
        return nil;
    if ([name isEqualToString:@"au_rack_close"]) {
        closeRack(r);
        [racks removeObjectForKey:[a[@"rack"] description]];
        return @{@"closed": a[@"rack"]};
    }
    NSDictionary *map = @{@"au_params": @"params", @"au_set": @"set", @"au_presets": @"presets",
                          @"au_load_preset": @"load_preset", @"au_save_preset": @"save_preset", @"au_render": @"render"};
    NSString *cmd = map[name];
    if (!cmd) {
        *error = [NSString stringWithFormat:@"unknown tool %@", name];
        return nil;
    }
    NSMutableDictionary *args = [a mutableCopy];
    [args removeObjectForKey:@"rack"];
    return call(r, cmd, args, error);
}

static int run(void)
{
    signal(SIGPIPE, SIG_IGN);
    racks = [NSMutableDictionary dictionary];
    std::vector<char> line;
    for (;;) {
        line.clear();
        int c;
        while ((c = getchar()) != EOF && c != '\n')
            line.push_back((char)c);
        if (c == EOF && line.empty())
            break;
        @autoreleasepool {
            NSDictionary *m = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line.data() length:line.size()]
                                                              options:0 error:nil];
            if (![m isKindOfClass:NSDictionary.class])
                continue;
            id rid = m[@"id"];
            NSString *method = m[@"method"];
            NSDictionary *params = m[@"params"] ?: @{};
            if (!rid)
                continue; // 알림
            if ([method isEqualToString:@"initialize"]) {
                NSString *want = params[@"protocolVersion"];
                send(@{@"jsonrpc": @"2.0", @"id": rid,
                       @"result": @{@"protocolVersion": want.length ? want : kProtocol,
                                    @"capabilities": @{@"tools": @{}},
                                    @"serverInfo": @{@"name": @"au-mcp", @"version": @VS_VERSION},
                                    @"instructions": @"Hosts this Mac's Audio Unit plug-ins (instruments like Sylenth1 "
                                                     @"or Drumazon, and effects) headless: open a rack (instrument + "
                                                     @"effect chain), set parameters, render notes to WAV, save "
                                                     @".aupreset files Logic can load. Close racks when done."}});
            } else if ([method isEqualToString:@"ping"]) {
                send(@{@"jsonrpc": @"2.0", @"id": rid, @"result": @{}});
            } else if ([method isEqualToString:@"tools/list"]) {
                send(@{@"jsonrpc": @"2.0", @"id": rid, @"result": @{@"tools": tools()}});
            } else if ([method isEqualToString:@"tools/call"]) {
                NSString *e = nil;
                id res = callTool(params[@"name"], params[@"arguments"] ?: @{}, &e);
                send(@{@"jsonrpc": @"2.0", @"id": rid,
                       @"result": @{@"content": @[@{@"type": @"text", @"text": e ?: pretty(res ?: @{})}],
                                    @"isError": @(e != nil)}});
            } else {
                send(@{@"jsonrpc": @"2.0", @"id": rid,
                       @"error": @{@"code": @(-32601), @"message": [@"unknown method " stringByAppendingString:method ?: @""]}});
            }
        }
    }
    for (NSValue *v in racks.allValues)
        closeRack((Rack *)v.pointerValue);
    return 0;
}

} // namespace server

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--worker") == 0)
            return worker::run();
        return server::run();
    }
}
