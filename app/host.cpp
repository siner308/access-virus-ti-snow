// host.cpp - Engine 구현: VST3 모듈 로드, 처리 루프, MIDI → VST3 이벤트/파라미터 변환, 스텝 시퀀서
#include "host.h"
#include <algorithm>
#include <cmath>

#include "public.sdk/source/common/memorystream.h"
#include "public.sdk/source/vst/hosting/eventlist.h"
#include "public.sdk/source/vst/hosting/hostclasses.h"
#include "public.sdk/source/vst/hosting/module.h"
#include "public.sdk/source/vst/hosting/parameterchanges.h"
#include "public.sdk/source/vst/hosting/processdata.h"
#include "pluginterfaces/gui/iplugview.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstevents.h"
#include "pluginterfaces/vst/ivstmidicontrollers.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "base/source/fstring.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

using namespace Steinberg;
using namespace Steinberg::Vst;

namespace vs {

namespace {

// 플러그인이 보기에 우리는 "Virus Standalone"이라는 호스트다
struct AppHost : HostApplication {
    tresult PLUGIN_API getName(String128 name) override
    {
        String str("Virus Standalone");
        str.copyTo16(name, 0, 127);
        return kResultTrue;
    }
};

// 에디터에서 사용자가 움직인 값은 다음 블록의 입력 파라미터로 플러그인에 다시 들어간다
struct Handler : IComponentHandler {
    Engine *engine = nullptr;
    tresult PLUGIN_API beginEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API performEdit(ParamID id, ParamValue v) override
    {
        engine->queueParam(id, v);
        return kResultOk;
    }
    tresult PLUGIN_API endEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API restartComponent(int32) override { return kResultOk; } // 지연 변경 등: 독립 실행에선 무시
    tresult PLUGIN_API queryInterface(const TUID iid, void **obj) override
    {
        if (FUnknownPrivate::iidEqual(iid, IComponentHandler::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) {
            *obj = static_cast<IComponentHandler *>(this);
            return kResultOk;
        }
        *obj = nullptr;
        return kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1000; } // Engine이 수명을 가진다
    uint32 PLUGIN_API release() override { return 1000; }
};

constexpr ParamID kNoParam = 0xFFFFFFFF;

} // namespace

struct Engine::Impl {
    VST3::Hosting::Module::Ptr module;
    IPtr<AppHost> host;
    Handler handler;
    IPtr<IComponent> comp;
    FUnknownPtr<IAudioProcessor> proc;
    FUnknownPtr<IEditController> ctl;
    std::array<std::array<ParamID, 130>, 16> ccMap{}; // [채널][CC 0..127, 128 = 애프터터치, 129 = 피치벤드]
    HostProcessData data;
    EventList events{1024};
    ParameterChanges inParams{256};
    ParameterChanges outParams{256};
    ProcessContext ctx{};
};

Engine::Engine()
{
    pendingMidi_.reserve(1024), midiScratch_.reserve(1024);
    pendingParams_.reserve(1024), paramScratch_.reserve(1024);
    seqEvents_.reserve(4 * SeqPattern::kMaxNotes); // 오디오 스레드에서 늘지 않게
    held_.fill(-1);
    autoSentId_.fill(AutoLane::kNone);
}

Engine::~Engine()
{
    stop();
    unload();
}

bool Engine::load(const std::string &vst3Path, PluginKind kind, std::string &error)
{
    unload();
    auto *im = new Impl;
    im->module = VST3::Hosting::Module::create(vst3Path, error);
    if (!im->module) {
        delete im;
        return false;
    }
    im->host = owned(new AppHost);
    im->handler.engine = this;
    auto factory = im->module->getFactory();
    factory.setHostContext(im->host);
    // Snow는 "TI Revive (Snow)" 클래스(4파트 Snow 에디터), 그 밖에는 "TI Revive"
    const std::string want = kind == PluginKind::Snow ? "TI Revive (Snow)" : "TI Revive";
    VST3::Hosting::ClassInfo found;
    bool ok = false;
    for (auto &ci : factory.classInfos())
        if (ci.category() == kVstAudioEffectClass && ci.name() == want) {
            found = ci;
            ok = true;
            break;
        }
    if (!ok) {
        error = "플러그인에 \"" + want + "\" 클래스가 없습니다";
        delete im;
        return false;
    }
    im->comp = factory.createInstance<IComponent>(found.ID());
    if (!im->comp || im->comp->initialize(im->host) != kResultOk) {
        error = "플러그인 초기화 실패";
        im->comp = nullptr;
        delete im;
        return false;
    }
    im->proc = FUnknownPtr<IAudioProcessor>(im->comp);
    im->ctl = FUnknownPtr<IEditController>(im->comp);
    if (!im->proc || !im->ctl) {
        error = "플러그인이 오디오 프로세서/컨트롤러를 제공하지 않습니다";
        im->comp->terminate();
        delete im;
        return false;
    }
    im->ctl->setComponentHandler(&im->handler);
    // MIDI 컨트롤러 → 파라미터 매핑은 미리 받아 둔다 (오디오 스레드에서 플러그인에 묻지 않게)
    FUnknownPtr<IMidiMapping> map(im->comp);
    for (int ch = 0; ch < 16; ch++)
        for (int c = 0; c < 130; c++) {
            ParamID id = kNoParam;
            if (!map || map->getMidiControllerAssignment(0, (int16)ch, (CtrlNumber)c, id) != kResultTrue)
                id = kNoParam;
            im->ccMap[(size_t)ch][(size_t)c] = id;
        }
    impl_ = im;
    return true;
}

void Engine::unload()
{
    if (!impl_)
        return;
    stop();
    params_.clear();
    impl_->ctl->setComponentHandler(nullptr);
    impl_->comp->terminate();
    impl_->ctl = FUnknownPtr<IEditController>();
    impl_->proc = FUnknownPtr<IAudioProcessor>();
    impl_->comp = nullptr;
    impl_->module.reset();
    delete impl_;
    impl_ = nullptr;
}

bool Engine::start(double sampleRate, int maxBlock, std::string &error)
{
    if (!impl_) {
        error = "플러그인이 로드되지 않았습니다";
        return false;
    }
    stop();
    sampleRate_ = sampleRate;
    maxBlock_ = std::max(32, std::min(maxBlock, 4096));
    ProcessSetup setup{kRealtime, kSample32, maxBlock_, sampleRate};
    if (impl_->proc->setupProcessing(setup) != kResultOk) {
        error = "setupProcessing 실패";
        return false;
    }
    const int32 nOut = impl_->comp->getBusCount(kAudio, kOutput);
    for (int32 b = 0; b < nOut; b++)
        impl_->comp->activateBus(kAudio, kOutput, b, b == 0); // Out 1만 쓴다
    if (impl_->comp->getBusCount(kEvent, kInput) > 0)
        impl_->comp->activateBus(kEvent, kInput, 0, true);
    if (impl_->comp->setActive(true) != kResultOk) {
        error = "플러그인 활성화 실패";
        return false;
    }
    impl_->data.prepare(*impl_->comp, maxBlock_, kSample32);
    impl_->data.inputEvents = &impl_->events;
    impl_->data.inputParameterChanges = &impl_->inParams;
    impl_->data.outputParameterChanges = &impl_->outParams;
    impl_->data.processContext = &impl_->ctx;
    impl_->data.processMode = kRealtime;
    impl_->ctx = {};
    totalSamples_ = 0;
    impl_->proc->setProcessing(true);
    active_ = true;
    return true;
}

void Engine::stop()
{
    if (!impl_ || !active_.exchange(false))
        return;
    impl_->proc->setProcessing(false);
    impl_->comp->setActive(false);
    impl_->data.unprepare();
}

Steinberg::IPlugView *Engine::createEditor()
{
    return impl_ ? impl_->ctl->createView(ViewType::kEditor) : nullptr;
}

std::vector<uint8_t> Engine::state()
{
    std::vector<uint8_t> out;
    if (!impl_)
        return out;
    auto *s = new MemoryStream;
    if (impl_->comp->getState(s) == kResultOk) {
        out.assign((const uint8_t *)s->getData(), (const uint8_t *)s->getData() + s->getSize());
    }
    s->release();
    return out;
}

bool Engine::setState(const std::vector<uint8_t> &data)
{
    if (!impl_ || data.empty())
        return false;
    auto *s = new MemoryStream((void *)data.data(), (TSize)data.size());
    const bool ok = impl_->comp->setState(s) == kResultOk;
    s->release();
    return ok;
}

void Engine::sendMidi(uint8_t status, uint8_t d1, uint8_t d2)
{
    std::lock_guard<std::mutex> g(lock_);
    if (pendingMidi_.size() < 4096)
        pendingMidi_.push_back({status, d1, d2});
}

void Engine::allNotesOff(int channel)
{
    for (int n = 0; n < 128; n++)
        sendMidi((uint8_t)(0x80 | (channel & 15)), (uint8_t)n, 0);
}

void Engine::queueParam(uint32_t id, double value)
{
    std::lock_guard<std::mutex> g(lock_);
    if (pendingParams_.size() < 4096)
        pendingParams_.push_back({id, value});
}

namespace {
std::string utf8(const String128 s16)
{
    String s(s16);
    s.toMultiByte(kCP_Utf8);
    return s.text8() ? s.text8() : "";
}
} // namespace

const std::vector<ParamInfo> &Engine::parameters()
{
    if (!params_.empty() || !impl_)
        return params_;
    const int32 n = impl_->ctl->getParameterCount();
    for (int32 i = 0; i < n; i++) {
        ParameterInfo pi{};
        if (impl_->ctl->getParameterInfo(i, pi) != kResultOk)
            continue;
        if (pi.flags & (ParameterInfo::kIsHidden | ParameterInfo::kIsReadOnly))
            continue;
        params_.push_back({pi.id, utf8(pi.title), utf8(pi.units), (int)pi.stepCount, pi.defaultNormalizedValue});
    }
    return params_;
}

const ParamInfo *Engine::paramInfo(uint32_t id)
{
    for (const ParamInfo &p : parameters())
        if (p.id == id)
            return &p;
    return nullptr;
}

double Engine::paramValue(uint32_t id) { return impl_ ? impl_->ctl->getParamNormalized(id) : 0; }

std::string Engine::paramText(uint32_t id, double value)
{
    if (!impl_)
        return "";
    String128 s{};
    if (impl_->ctl->getParamStringByValue(id, value, s) != kResultOk)
        return "";
    return utf8(s);
}

bool Engine::paramFromText(uint32_t id, const std::string &text, double &value)
{
    if (!impl_)
        return false;
    String s(text.c_str());
    s.toWideString(kCP_Utf8);
    ParamValue v = 0;
    if (impl_->ctl->getParamValueByString(id, (TChar *)s.text16(), v) != kResultOk)
        return false;
    value = v;
    return true;
}

void Engine::setParam(uint32_t id, double value)
{
    if (!impl_)
        return;
    value = std::max(0.0, std::min(value, 1.0));
    impl_->ctl->setParamNormalized(id, value);
    queueParam(id, value);
}

void Engine::showParam(uint32_t id, double value)
{
    if (impl_)
        impl_->ctl->setParamNormalized(id, std::max(0.0, std::min(value, 1.0)));
}

void Engine::setPattern(const SeqPattern &p)
{
    std::lock_guard<std::mutex> g(lock_);
    seqShared_ = p;
    seqDirty_ = true;
}

void Engine::setTempo(double bpm) { tempoWanted_ = std::max(20.0, std::min(bpm, 300.0)); }
void Engine::setPlaying(bool playing) { playingWanted_ = playing; }

void Engine::render(float *left, float *right, int frames)
{
    if (!active_.load()) {
        std::memset(left, 0, sizeof(float) * (size_t)frames);
        std::memset(right, 0, sizeof(float) * (size_t)frames);
        return;
    }
    for (int done = 0; done < frames;) {
        const int n = std::min(frames - done, maxBlock_);
        processBlock(left + done, right + done, n);
        done += n;
    }
}

void Engine::addMidi(const Msg &m, int offset)
{
    const uint8_t st = m.s & 0xF0, ch = m.s & 0x0F;
    Event e{};
    e.busIndex = 0;
    e.sampleOffset = offset;
    e.flags = Event::kIsLive;
    auto param = [&](int ctl, double v) {
        const ParamID id = impl_->ccMap[ch][(size_t)ctl];
        if (id == kNoParam)
            return;
        int32 qi = 0, pi = 0;
        if (IParamValueQueue *q = impl_->inParams.addParameterData(id, qi))
            q->addPoint(offset, v, pi);
    };
    switch (st) {
    case 0x90:
        if (m.d2 > 0) {
            e.type = Event::kNoteOnEvent;
            e.noteOn.channel = ch;
            e.noteOn.pitch = m.d1;
            e.noteOn.velocity = m.d2 / 127.f;
            e.noteOn.noteId = -1;
            impl_->events.addEvent(e);
            break;
        }
        [[fallthrough]];
    case 0x80:
        e.type = Event::kNoteOffEvent;
        e.noteOff.channel = ch;
        e.noteOff.pitch = m.d1;
        e.noteOff.velocity = st == 0x80 ? m.d2 / 127.f : 0.f;
        e.noteOff.noteId = -1;
        impl_->events.addEvent(e);
        break;
    case 0xA0:
        e.type = Event::kPolyPressureEvent;
        e.polyPressure.channel = ch;
        e.polyPressure.pitch = m.d1;
        e.polyPressure.pressure = m.d2 / 127.f;
        e.polyPressure.noteId = -1;
        impl_->events.addEvent(e);
        break;
    case 0xB0:
        if (m.d1 < 128)
            param(m.d1, m.d2 / 127.0);
        break;
    case 0xD0:
        param(kAfterTouch, m.d1 / 127.0);
        break;
    case 0xE0:
        param(kPitchBend, ((m.d2 << 7) | m.d1) / 16383.0);
        break;
    default:
        break;
    }
}

// 노트마다 시작 시점에 누르고 길이가 지나면 뗀다 (패턴 길이로 반복). 블록 안 샘플 위치까지 맞춘다.
void Engine::runSequencer(int n)
{
    seqEvents_.clear();
    auto releaseAll = [&] {
        for (int p = 0; p < 128; p++)
            if (held_[(size_t)p] >= 0)
                seqEvents_.push_back({0, false, (uint8_t)p, 0}), held_[(size_t)p] = -1;
    };
    const bool want = playingWanted_.load();
    if (!want) {
        if (seqPlaying_) { // 멈춤: 눌린 노트를 모두 뗀다
            releaseAll();
            seqPlaying_ = false;
            playStep_ = -1;
            playTick_ = -1;
        }
    } else {
        if (!seqPlaying_) {
            seqPlaying_ = true;
            seqAbs_ = 0;
            seqChannel_ = seq_.channel;
            autoSentId_.fill(AutoLane::kNone); // 재생을 시작하면 레인의 첫 값을 바로 보낸다
        }
        if (seq_.channel != seqChannel_) { // 채널이 바뀌면 이전 채널 노트를 먼저 뗀다
            releaseAll();
            for (auto &ev : seqEvents_)
                addMidi({(uint8_t)(0x80 | seqChannel_), ev.pitch, 0}, ev.offset);
            seqEvents_.clear();
            seqChannel_ = seq_.channel;
        }
        seqTempo_ = tempoWanted_.load();
        const double spt = sampleRate_ * 60.0 / seqTempo_ / 4.0 / SeqPattern::kTicksPerStep; // 틱 하나의 샘플 수
        const int steps = std::max(1, std::min(seq_.steps, SeqPattern::kMaxSteps));
        const int64_t loop = (int64_t)steps * SeqPattern::kTicksPerStep;
        const int64_t end = seqAbs_ + n;
        const int count = std::max(0, std::min(seq_.count, SeqPattern::kMaxNotes));
        for (int i = 0; i < count; i++) {
            const SeqNote &nt = seq_.notes[(size_t)i];
            if (nt.start >= loop || nt.len == 0 || nt.pitch > 127)
                continue;
            // 이 블록에 들어오는 반복 회차: 반올림 때문에 앞뒤 회차도 본다 (같은 회차가 두 블록에 걸리지 않는다)
            const int64_t m0 = (int64_t)std::floor((seqAbs_ / spt - nt.start) / (double)loop);
            for (int64_t m = std::max<int64_t>(0, m0 - 1); m <= m0 + 1; m++) {
                const int64_t at = (int64_t)std::llround((double)(m * loop + nt.start) * spt);
                if (at < seqAbs_ || at >= end)
                    continue;
                const int off = (int)(at - seqAbs_);
                const int64_t len = std::min<int64_t>(nt.len, loop - nt.start); // 패턴 끝에서 자른다
                const int64_t offAt = std::max<int64_t>(at + 1, (int64_t)std::llround((double)(m * loop + nt.start + len) * spt) - 1);
                if (held_[nt.pitch] >= 0) // 이어지는 같은 음: 다시 누르기 전에 뗀다
                    seqEvents_.push_back({off, false, nt.pitch, 0});
                seqEvents_.push_back({off, true, nt.pitch, (uint8_t)std::max<int>(1, nt.vel)});
                held_[nt.pitch] = offAt;
            }
        }
        for (int p = 0; p < 128; p++) {
            const int64_t t = held_[(size_t)p];
            if (t >= 0 && t < end) {
                seqEvents_.push_back({(int)std::max<int64_t>(0, t - seqAbs_), false, (uint8_t)p, 0});
                held_[(size_t)p] = -1;
            }
        }
        const double tick = std::fmod(seqAbs_ / spt, (double)loop);
        runAutomation(tick);
        playTick_ = tick;
        playStep_ = (int)(tick / SeqPattern::kTicksPerStep);
        seqAbs_ = end;
    }
    // 같은 위치에선 오프가 먼저 (VST3 이벤트는 샘플 위치 순서)
    std::stable_sort(seqEvents_.begin(), seqEvents_.end(), [](const SeqEv &a, const SeqEv &b) {
        return a.offset != b.offset ? a.offset < b.offset : (!a.on && b.on);
    });
    for (auto &ev : seqEvents_)
        addMidi({(uint8_t)((ev.on ? 0x90 : 0x80) | seqChannel_), ev.pitch, ev.on ? ev.vel : (uint8_t)0}, ev.offset);
}

// 블록 처음의 재생 위치에서 레인 값을 계산해 입력 파라미터로 넣는다
void Engine::runAutomation(double tick)
{
    const int64_t minGap = (int64_t)(sampleRate_ * 0.02);
    for (int l = 0; l < SeqPattern::kMaxLanes; l++) {
        const AutoLane &lane = seq_.lanes[(size_t)l];
        if (!lane.used())
            continue;
        const double v = std::max(0.0, std::min(lane.valueAt(tick), 1.0));
        const bool fresh = autoSentId_[(size_t)l] != lane.id;
        if (!fresh && (std::fabs(v - autoSent_[(size_t)l]) < 1.0 / 127.0 || totalSamples_ - autoSentAt_[(size_t)l] < minGap))
            continue;
        int32 qi = 0, pi = 0;
        if (IParamValueQueue *q = impl_->inParams.addParameterData(lane.id, qi))
            q->addPoint(0, v, pi);
        autoSent_[(size_t)l] = v, autoSentAt_[(size_t)l] = totalSamples_, autoSentId_[(size_t)l] = lane.id;
    }
}

void Engine::processBlock(float *left, float *right, int n)
{
    Impl &im = *impl_;
    im.events.clear();
    im.inParams.clearQueue();
    im.outParams.clearQueue();
    if (lock_.try_lock()) { // 못 잡으면 다음 블록에 넘긴다 (오디오 스레드는 기다리지 않는다)
        midiScratch_.swap(pendingMidi_);
        paramScratch_.swap(pendingParams_);
        if (seqDirty_) {
            seq_ = seqShared_;
            seqDirty_ = false;
        }
        lock_.unlock();
    }
    for (const ParamMsg &p : paramScratch_) {
        int32 qi = 0, pi = 0;
        if (IParamValueQueue *q = im.inParams.addParameterData(p.id, qi))
            q->addPoint(0, p.v, pi);
    }
    paramScratch_.clear();
    for (const Msg &m : midiScratch_)
        addMidi(m, 0);
    midiScratch_.clear();
    runSequencer(n);

    ProcessContext &c = im.ctx;
    c.state = ProcessContext::kTempoValid | ProcessContext::kTimeSigValid | ProcessContext::kContTimeValid |
              ProcessContext::kSystemTimeValid | ProcessContext::kProjectTimeMusicValid | ProcessContext::kBarPositionValid |
              (seqPlaying_ ? ProcessContext::kPlaying : 0);
    c.sampleRate = sampleRate_;
    c.tempo = seqTempo_ = tempoWanted_.load();
    c.timeSigNumerator = 4;
    c.timeSigDenominator = 4;
    const int64_t pos = seqPlaying_ ? seqAbs_ - n : 0; // runSequencer가 이미 seqAbs_를 블록 끝으로 옮겼다
    c.projectTimeSamples = pos;
    c.projectTimeMusic = pos / sampleRate_ * seqTempo_ / 60.0; // 4분음표 단위
    c.barPositionMusic = std::floor(c.projectTimeMusic / 4.0) * 4.0;
    c.continousTimeSamples = totalSamples_;
    c.systemTime = std::chrono::duration_cast<std::chrono::nanoseconds>(
                       std::chrono::steady_clock::now().time_since_epoch()).count();

    im.data.numSamples = n;
    if (im.proc->process(im.data) == kResultOk && im.data.numOutputs > 0 && im.data.outputs[0].numChannels >= 2) {
        std::memcpy(left, im.data.outputs[0].channelBuffers32[0], sizeof(float) * (size_t)n);
        std::memcpy(right, im.data.outputs[0].channelBuffers32[1], sizeof(float) * (size_t)n);
        float pk = 0.f;
        for (int i = 0; i < n; i++)
            pk = std::max(pk, std::max(std::fabs(left[i]), std::fabs(right[i])));
        if (pk > outPeak_.load(std::memory_order_relaxed))
            outPeak_.store(pk, std::memory_order_relaxed);
    } else {
        std::memset(left, 0, sizeof(float) * (size_t)n);
        std::memset(right, 0, sizeof(float) * (size_t)n);
    }
    totalSamples_ += n;
}

} // namespace vs
