// midi_input.mm - CoreMIDI 입력 (MIDI 1.0 UMP 이벤트 리스트)
#include "midi_input.h"
#import <Foundation/Foundation.h>

namespace vs {

namespace {

std::string endpointName(MIDIEndpointRef e)
{
    CFStringRef s = nullptr;
    if (MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s) != noErr || !s)
        return {};
    char buf[256] = {};
    CFStringGetCString(s, buf, sizeof buf, kCFStringEncodingUTF8);
    CFRelease(s);
    return buf;
}

bool skipSource(const std::string &name)
{
    NSString *n = [[NSString stringWithUTF8String:name.c_str()] lowercaseString];
    return [n containsString:@"virus"] || [n containsString:@"ti revive"] || [n containsString:@"virus standalone"];
}

// UMP 메시지 종류별 길이(32비트 워드 수)
int umpWords(uint32_t w)
{
    static const int len[16] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};
    return len[w >> 28];
}

} // namespace

bool MidiInput::open(Fn fn, std::string &error)
{
    close();
    fn_ = std::move(fn);
    MidiInput *self = this;
    OSStatus st = MIDIClientCreateWithBlock(CFSTR("Virus Standalone"), &client_, ^(const MIDINotification *n) {
      if (n->messageID == kMIDIMsgSetupChanged)
          dispatch_async(dispatch_get_main_queue(), ^{
            self->rescan();
          });
    });
    if (st != noErr) {
        error = "CoreMIDI 클라이언트를 만들 수 없습니다";
        return false;
    }
    st = MIDIInputPortCreateWithProtocol(client_, CFSTR("Input"), kMIDIProtocol_1_0, &port_,
                                         ^(const MIDIEventList *list, void *) {
                                           const MIDIEventPacket *p = &list->packet[0];
                                           for (UInt32 i = 0; i < list->numPackets; i++) {
                                               for (UInt32 k = 0; k < p->wordCount;) {
                                                   const uint32_t w = p->words[k];
                                                   if ((w >> 28) == 0x2) { // MIDI 1.0 채널 보이스 메시지
                                                       const uint8_t s = (w >> 16) & 0xFF;
                                                       if (s >= 0x80 && s < 0xF0 && self->fn_)
                                                           self->fn_(s, (w >> 8) & 0x7F, w & 0x7F);
                                                   }
                                                   k += (UInt32)umpWords(w);
                                               }
                                               p = MIDIEventPacketNext(p);
                                           }
                                         });
    if (st != noErr) {
        error = "CoreMIDI 입력 포트를 만들 수 없습니다";
        close();
        return false;
    }
    rescan();
    return true;
}

void MidiInput::rescan()
{
    if (!port_)
        return;
    std::lock_guard<std::mutex> g(mu_);
    for (MIDIEndpointRef s : sources_)
        MIDIPortDisconnectSource(port_, s);
    sources_.clear();
    names_.clear();
    const ItemCount n = MIDIGetNumberOfSources();
    for (ItemCount i = 0; i < n; i++) {
        MIDIEndpointRef src = MIDIGetSource(i);
        const std::string name = endpointName(src);
        if (skipSource(name))
            continue;
        if (MIDIPortConnectSource(port_, src, nullptr) == noErr) {
            sources_.push_back(src);
            names_.push_back(name);
        }
    }
}

void MidiInput::close()
{
    if (port_) {
        MIDIPortDispose(port_);
        port_ = 0;
    }
    if (client_) {
        MIDIClientDispose(client_);
        client_ = 0;
    }
    std::lock_guard<std::mutex> g(mu_);
    sources_.clear();
    names_.clear();
}

std::vector<std::string> MidiInput::connected() const
{
    std::lock_guard<std::mutex> g(mu_);
    return names_;
}

} // namespace vs
