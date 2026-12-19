// audio_output.mm - AUHAL 출력 유닛 하나로 선택한 장치에 float 스테레오를 낸다
#include "audio_output.h"
#import <Foundation/Foundation.h>
#include <algorithm>

namespace vs {

namespace {

template <typename T> bool getProp(AudioObjectID obj, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope, T &out)
{
    AudioObjectPropertyAddress a{sel, scope, kAudioObjectPropertyElementMain};
    UInt32 size = sizeof(T);
    return AudioObjectGetPropertyData(obj, &a, 0, nullptr, &size, &out) == noErr;
}

std::string cfString(CFStringRef s)
{
    if (!s)
        return {};
    char buf[512] = {};
    CFStringGetCString(s, buf, sizeof buf, kCFStringEncodingUTF8);
    return buf;
}

std::string stringProp(AudioObjectID obj, AudioObjectPropertySelector sel)
{
    CFStringRef s = nullptr;
    AudioObjectPropertyAddress a{sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = sizeof s;
    if (AudioObjectGetPropertyData(obj, &a, 0, nullptr, &size, &s) != noErr || !s)
        return {};
    std::string r = cfString(s);
    CFRelease(s);
    return r;
}

int outputChannels(AudioDeviceID id)
{
    AudioObjectPropertyAddress a{kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput,
                                 kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(id, &a, 0, nullptr, &size) != noErr || size == 0)
        return 0;
    std::vector<uint8_t> buf(size);
    auto *list = reinterpret_cast<AudioBufferList *>(buf.data());
    if (AudioObjectGetPropertyData(id, &a, 0, nullptr, &size, list) != noErr)
        return 0;
    int n = 0;
    for (UInt32 i = 0; i < list->mNumberBuffers; i++)
        n += (int)list->mBuffers[i].mNumberChannels;
    return n;
}

} // namespace

std::vector<OutputDevice> AudioOutput::outputDevices()
{
    std::vector<OutputDevice> out;
    AudioObjectPropertyAddress a{kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal,
                                 kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, nullptr, &size) != noErr)
        return out;
    std::vector<AudioDeviceID> ids(size / sizeof(AudioDeviceID));
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, nullptr, &size, ids.data()) != noErr)
        return out;
    for (AudioDeviceID id : ids)
        if (outputChannels(id) >= 2)
            out.push_back({id, deviceName(id), deviceUID(id)});
    return out;
}

AudioDeviceID AudioOutput::defaultOutput()
{
    AudioDeviceID id = 0;
    getProp(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, id);
    return id;
}

AudioDeviceID AudioOutput::deviceForUID(const std::string &uid)
{
    for (auto &d : outputDevices())
        if (d.uid == uid)
            return d.id;
    return 0;
}

std::string AudioOutput::deviceName(AudioDeviceID id) { return stringProp(id, kAudioObjectPropertyName); }
std::string AudioOutput::deviceUID(AudioDeviceID id) { return stringProp(id, kAudioDevicePropertyDeviceUID); }

bool AudioOutput::open(AudioDeviceID device, RenderFn fn, std::string &error)
{
    close();
    if (device == 0)
        device = defaultOutput();
    if (device == 0) {
        error = "출력 장치가 없습니다";
        return false;
    }
    AudioComponentDescription desc{kAudioUnitType_Output, kAudioUnitSubType_HALOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent comp = AudioComponentFindNext(nullptr, &desc);
    if (!comp || AudioComponentInstanceNew(comp, &unit_) != noErr) {
        error = "AUHAL을 만들 수 없습니다";
        unit_ = nullptr;
        return false;
    }
    UInt32 one = 1, zero = 0;
    AudioUnitSetProperty(unit_, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &one, sizeof one);
    AudioUnitSetProperty(unit_, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &zero, sizeof zero);
    if (AudioUnitSetProperty(unit_, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                             sizeof device) != noErr) {
        error = "출력 장치를 열 수 없습니다: " + deviceName(device);
        close();
        return false;
    }
    Float64 rate = 48000;
    getProp(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, rate);
    // 작은 버퍼일수록 TI Revive의 지연도 줄어든다 (원본처럼 버퍼를 따라간다)
    UInt32 frames = 256;
    AudioObjectPropertyAddress fa{kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal,
                                  kAudioObjectPropertyElementMain};
    AudioObjectSetPropertyData(device, &fa, 0, nullptr, sizeof frames, &frames);

    AudioStreamBasicDescription f{};
    f.mSampleRate = rate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 32;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = 4;
    f.mBytesPerPacket = 4;
    AudioUnitSetProperty(unit_, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);

    UInt32 maxf = 4096;
    AudioUnitSetProperty(unit_, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxf, sizeof maxf);
    fn_ = std::move(fn);
    AURenderCallbackStruct cb{&AudioOutput::renderProc, this};
    AudioUnitSetProperty(unit_, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb);
    if (AudioUnitInitialize(unit_) != noErr) {
        error = "오디오 장치 초기화 실패";
        close();
        return false;
    }
    UInt32 size = sizeof maxf;
    AudioUnitGetProperty(unit_, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxf, &size);
    UInt32 actual = frames;
    UInt32 asz = sizeof actual;
    AudioObjectGetPropertyData(device, &fa, 0, nullptr, &asz, &actual);
    device_ = device;
    rate_ = rate;
    maxFrames_ = (int)maxf;
    bufferFrames_ = (int)std::max<UInt32>(32, std::min<UInt32>(actual, maxf));
    return true;
}

void AudioOutput::close()
{
    stop();
    if (unit_) {
        AudioUnitUninitialize(unit_);
        AudioComponentInstanceDispose(unit_);
        unit_ = nullptr;
    }
    device_ = 0;
}

bool AudioOutput::start()
{
    if (!unit_ || running_)
        return running_;
    running_ = AudioOutputUnitStart(unit_) == noErr;
    return running_;
}

void AudioOutput::stop()
{
    if (unit_ && running_)
        AudioOutputUnitStop(unit_); // 돌아오면 렌더 콜백은 더 불리지 않는다
    running_ = false;
}

OSStatus AudioOutput::renderProc(void *ref, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32 frames,
                                 AudioBufferList *io)
{
    auto *self = static_cast<AudioOutput *>(ref);
    if (io->mNumberBuffers < 2)
        return noErr;
    auto *l = static_cast<float *>(io->mBuffers[0].mData);
    auto *r = static_cast<float *>(io->mBuffers[1].mData);
    if (self->fn_)
        self->fn_(l, r, (int)frames);
    else {
        memset(l, 0, frames * sizeof(float));
        memset(r, 0, frames * sizeof(float));
    }
    return noErr;
}

} // namespace vs
