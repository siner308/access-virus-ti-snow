// audio_output.h - CoreAudio(AUHAL) 출력: 장치의 렌더 콜백에서 Engine::render를 부른다
#pragma once
#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioToolbox.h>
#include <functional>
#include <string>
#include <vector>

namespace vs {

struct OutputDevice {
    AudioDeviceID id;
    std::string name;
    std::string uid;
};

class AudioOutput {
public:
    using RenderFn = std::function<void(float *left, float *right, int frames)>;

    ~AudioOutput() { close(); }
    // device 0 = 시스템 기본 출력
    bool open(AudioDeviceID device, RenderFn fn, std::string &error);
    void close();
    bool start();
    void stop();

    double sampleRate() const { return rate_; }
    int maxFrames() const { return maxFrames_; }
    // 장치가 한 번에 부르는 프레임 수 (보통 256). 플러그인에는 이 값을 최대 블록으로 알린다:
    // TI Revive의 지연은 호스트가 알린 최대 블록을 따라가므로, 4096을 알리면 지연이 80 ms 넘게 붙는다
    int bufferFrames() const { return bufferFrames_; }
    AudioDeviceID device() const { return device_; }

    static std::vector<OutputDevice> outputDevices();
    static AudioDeviceID defaultOutput();
    static AudioDeviceID deviceForUID(const std::string &uid);
    static std::string deviceName(AudioDeviceID id);
    static std::string deviceUID(AudioDeviceID id);

private:
    static OSStatus renderProc(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                               UInt32 frames, AudioBufferList *io);
    AudioUnit unit_ = nullptr;
    AudioDeviceID device_ = 0;
    RenderFn fn_;
    double rate_ = 48000;
    int maxFrames_ = 4096;
    int bufferFrames_ = 256;
    bool running_ = false;
};

} // namespace vs
