// midi_input.h - 모든 CoreMIDI 입력(건반 등)을 받아 3바이트 채널 메시지로 넘긴다.
// Virus 자신과 TI Revive broker가 만든 포트는 되먹임을 막으려고 연결하지 않는다.
#pragma once
#include <CoreMIDI/CoreMIDI.h>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace vs {

class MidiInput {
public:
    using Fn = std::function<void(uint8_t status, uint8_t d1, uint8_t d2)>;
    ~MidiInput() { close(); }
    bool open(Fn fn, std::string &error);
    void rescan(); // 장치가 꽂히거나 빠지면 자동으로도 불린다
    void close();
    std::vector<std::string> connected() const;

private:
    MIDIClientRef client_ = 0;
    MIDIPortRef port_ = 0;
    Fn fn_;
    mutable std::mutex mu_;
    std::vector<MIDIEndpointRef> sources_;
    std::vector<std::string> names_;
};

} // namespace vs
