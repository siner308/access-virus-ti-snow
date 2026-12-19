// host.h - TI Revive VST3 플러그인을 앱 안에서 띄우는 최소 VST3 호스트.
// 플러그인은 SingleComponentEffect(컴포넌트와 컨트롤러가 한 객체)라서 연결 프록시 없이 한 인스턴스만 다룬다.
// 오디오 스레드: render(). UI/MIDI 스레드: sendMidi(), queueParam(), setPattern() 등 (뮤텍스 try_lock으로 넘김).
#pragma once
#include <array>
#include <atomic>
#include <bitset>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace Steinberg {
class IPlugView;
}

namespace vs {

// 시퀀서 노트: 시작과 길이는 틱 (16분음표 한 칸 = kTicksPerStep 틱), Logic 피아노 롤처럼 길이를 자유롭게 둔다
struct SeqNote {
    uint16_t start = 0, len = 0; // 틱
    uint8_t pitch = 60, vel = 100;
};

// 오토메이션 레인: 파라미터 하나의 값 곡선 (점 사이는 직선, 첫 점 앞은 첫 값, 마지막 점 뒤는 마지막 값)
struct AutoPoint {
    uint16_t tick = 0; // 패턴 안 위치 (틱)
    float value = 0;   // 정규화 값 0..1 (VST3 파라미터 값)
};

struct AutoLane {
    static constexpr uint32_t kNone = 0xFFFFFFFF;
    static constexpr int kMaxPoints = 256;
    uint32_t id = kNone; // VST3 파라미터 ID
    int count = 0;       // tick 순서로 정렬해 둔다
    std::array<AutoPoint, kMaxPoints> pts{};
    bool used() const { return id != kNone && count > 0; }
    double valueAt(double tick) const
    {
        if (count <= 0)
            return 0;
        if (tick <= pts[0].tick)
            return pts[0].value;
        for (int i = 1; i < count; i++)
            if (tick <= pts[(size_t)i].tick) {
                const AutoPoint &a = pts[(size_t)i - 1], &b = pts[(size_t)i];
                const double t = b.tick > a.tick ? (tick - a.tick) / (double)(b.tick - a.tick) : 1.0;
                return a.value + (b.value - a.value) * t;
            }
        return pts[(size_t)count - 1].value;
    }
};

struct SeqPattern {
    static constexpr int kMaxSteps = 1024;   // 64마디 (16분음표 칸; 틱은 16비트라 1024 × 24까지 들어간다)
    static constexpr int kTicksPerStep = 24; // 16분음표 = 24틱: 32분, 64분, 셋잇단까지 나뉜다
    static constexpr int kMaxNotes = 1024;
    int steps = 16;
    int channel = 0;        // MIDI 채널 0..15 (Snow의 파트 1~4 = 채널 1~4)
    uint8_t velocity = 100; // 새 노트의 세기
    int count = 0;
    std::array<SeqNote, kMaxNotes> notes{};
    static constexpr int kMaxLanes = 8;
    std::array<AutoLane, kMaxLanes> lanes{}; // 재생 중에 파라미터를 움직인다 (DAW의 오토메이션)
    int ticks() const { return steps * kTicksPerStep; }
};

enum class PluginKind { Snow, TI };

struct ParamInfo {
    uint32_t id = 0;
    std::string title, units; // title 예: "[1] Filter1 Cutoff" ([n] = 파트)
    int steps = 0;            // 0 = 연속값, 그 밖에는 고를 수 있는 값의 수 - 1
    double def = 0;           // 기본값 (정규화)
};

class Engine {
public:
    Engine();
    ~Engine();

    bool load(const std::string &vst3Path, PluginKind kind, std::string &error);
    void unload();
    bool loaded() const { return impl_ != nullptr; }

    bool start(double sampleRate, int maxBlock, std::string &error); // setupProcessing + 활성화
    void stop();
    bool active() const { return active_.load(); }

    // 오디오 스레드: 플러그인 Out 1(Virus의 USB 1 출력)을 L/R로 채운다
    void render(float *left, float *right, int frames);
    // 지난 호출 이후 출력의 최대 절댓값(0..1+)을 돌려주고 0으로 되돌린다 (UI 스레드, 레벨 표시용)
    float takeOutputPeak() { return outPeak_.exchange(0.f); }

    Steinberg::IPlugView *createEditor(); // 호출자가 release

    std::vector<uint8_t> state();
    bool setState(const std::vector<uint8_t> &data);

    // 아무 스레드: 3바이트 MIDI 메시지 하나 (노트, CC, 피치벤드, 애프터터치)
    void sendMidi(uint8_t status, uint8_t d1, uint8_t d2);
    void allNotesOff(int channel);
    // 에디터에서 바뀐 파라미터를 다음 블록의 입력 파라미터로 되돌려 준다 (DAW가 하는 것과 같다)
    void queueParam(uint32_t id, double value);

    // 파라미터 (UI 스레드): 플러그인이 DAW 오토메이션용으로 내놓은 것들. 숨김 파라미터(CC 매핑용)는 뺀다
    const std::vector<ParamInfo> &parameters();
    const ParamInfo *paramInfo(uint32_t id);
    double paramValue(uint32_t id);
    std::string paramText(uint32_t id, double value);
    bool paramFromText(uint32_t id, const std::string &text, double &value);
    void setParam(uint32_t id, double value);  // 에디터 화면과 플러그인 처리 둘 다 (사용자가 노브를 돌린 것과 같다)
    void showParam(uint32_t id, double value); // 에디터 화면만 (오토메이션 재생: 처리는 오디오 스레드가 이미 했다)

    void setPattern(const SeqPattern &p);
    void setTempo(double bpm);
    void setPlaying(bool playing);
    bool playing() const { return playingWanted_.load(); }
    double tempo() const { return tempoWanted_.load(); }
    int playStep() const { return playStep_.load(); } // 재생 중인 칸, 멈춤이면 -1
    double playTick() const { return playTick_.load(); } // 재생 위치(틱), 멈춤이면 -1

private:
    struct Impl;
    struct Msg {
        uint8_t s, d1, d2;
    };
    struct ParamMsg {
        uint32_t id;
        double v;
    };
    void processBlock(float *left, float *right, int n);
    void addMidi(const Msg &m, int offset);
    void runSequencer(int n);

    Impl *impl_ = nullptr;
    std::atomic<bool> active_{false};
    std::atomic<float> outPeak_{0.f};

    // UI/MIDI 스레드 → 오디오 스레드
    std::mutex lock_;
    std::vector<Msg> pendingMidi_, midiScratch_;
    std::vector<ParamMsg> pendingParams_, paramScratch_;
    SeqPattern seqShared_;
    bool seqDirty_ = false;
    std::atomic<double> tempoWanted_{120.0};
    std::atomic<bool> playingWanted_{false};
    std::atomic<int> playStep_{-1};
    std::atomic<double> playTick_{-1};

    // 오디오 스레드 전용
    SeqPattern seq_;
    bool seqPlaying_ = false;
    double seqTempo_ = 120.0;
    int64_t seqAbs_ = 0;          // 재생 시작부터 센 샘플
    int64_t totalSamples_ = 0;    // 시작부터 센 샘플 (continuous time)
    int seqChannel_ = 0;
    std::array<int64_t, 128> held_{}; // 시퀀서가 누른 노트의 뗄 시점 (seqAbs_ 기준), -1 = 안 누름
    struct SeqEv {
        int offset;
        bool on;
        uint8_t pitch, vel;
    };
    std::vector<SeqEv> seqEvents_;
    // 오토메이션: 레인마다 마지막으로 보낸 값과 시점. 값이 1/127 넘게 바뀌고 20ms가 지났을 때만 보낸다 (Virus에 가는 메시지 수를 묶는다)
    std::array<double, SeqPattern::kMaxLanes> autoSent_{};
    std::array<int64_t, SeqPattern::kMaxLanes> autoSentAt_{};
    std::array<uint32_t, SeqPattern::kMaxLanes> autoSentId_{};
    void runAutomation(double tick);
    std::vector<ParamInfo> params_; // parameters()가 처음 불릴 때 채운다
    double sampleRate_ = 48000;
    int maxBlock_ = 512;
};

} // namespace vs
