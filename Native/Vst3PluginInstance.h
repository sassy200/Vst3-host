#pragma once
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/base/ibstream.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivstattributes.h"
#include "pluginterfaces/vst/ivstcomponent.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstevents.h"
#include "pluginterfaces/vst/ivsthostapplication.h"
#include "pluginterfaces/vst/ivstmessage.h"
#include "pluginterfaces/vst/ivstmidicontrollers.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vstspeaker.h"
#include <atomic>
#include <functional>
#include <string>
#include <vector>

namespace host {
using namespace Steinberg;

struct Msg { bool midi; uint32_t id; double value; uint8_t bytes[3]; int32 offset; };

// Single consumer (audio thread). Producers must serialise among themselves.
struct Ring {
    static const uint32_t N = 2048;
    Msg data[N];
    std::atomic<uint32_t> head{0}, tail{0};
    bool push(const Msg &m) {
        uint32_t h = head.load(std::memory_order_relaxed);
        if (h - tail.load(std::memory_order_acquire) >= N) return false;
        data[h % N] = m; head.store(h + 1, std::memory_order_release); return true;
    }
    bool pop(Msg &m) {
        uint32_t t = tail.load(std::memory_order_relaxed);
        if (t == head.load(std::memory_order_acquire)) return false;
        m = data[t % N]; tail.store(t + 1, std::memory_order_release); return true;
    }
};

class Instance {
public:
    static Instance *load(const std::string &binary, const std::string &bundleDir, double rate, int maxFrames, std::string &log);
    ~Instance();
    // Applies a new sample rate or block size to this instance. Call only while audio is not processing it.
    bool reconfigure(double rate, int maxFrames);
    // Whether the sound is being exported rather than played. Same rule: not while processing.
    void setOffline(bool on);
    // Switches on a side-chain input or an extra output, once the DAW is seen to use it. Same rule.
    void activate(bool input, int bus);
    // Audio thread: queue events, then process. No allocation or locks in host code.
    // Returns true when the message was a MIDI controller that moves a parameter, and says which in `moved`,
    // so that the plug-in's window can be told: the controller side never sees the MIDI itself.
    bool event(const Msg &m, Msg *moved = nullptr);
    // `side` may be null. `out` holds a left and a right pointer for each of `buses` outputs.
    void process(float **in, float **side, float *(*out)[2], int buses, int frames);
    // Too much is queued to take more before the next process call.
    bool full() const;
    // Forgets what is queued, for buffers that are not processed (bypass).
    void drop();
    // MIDI the plug-in sent during the last process call. Returns the length, or 0 past the end / for other events.
    int midiCount() const;
    int midiAt(int i, uint8_t bytes[3], int32 &offset) const;
    // Audio thread: where the host's song is, for the next process call. Without it the plug-in
    // is told 4/4 at tempo() with the transport stopped.
    struct Transport { double tempo, beat, barBeat, samplePosition, cycleStart, cycleEnd; int numerator, denominator;
                       bool playing, recording, cycling; };
    void transport(const Transport &t);
    void tempo(double bpm) { time.tempo = bpm; }
    // Samples of delay and of tail. Not for the audio thread.
    uint32_t latencySamples() const { return proc->getLatencySamples(); }
    uint32_t tailSamples() const { return proc->getTailSamples(); }
    std::function<void(int32)> onRestart;

    Vst::IEditController *controller() const { return ctl; }
    Vst::IComponent *component() const { return comp; }
    IPluginFactory *pluginFactory() const { return factory; }
    std::vector<uint8_t> componentState() const;
    std::vector<uint8_t> controllerState() const;
    void restore(const std::vector<uint8_t> &comp, const std::vector<uint8_t> &ctrl);
    std::function<void(uint32_t, double)> onEdit;

    struct Events;
    struct Changes;
    struct Context;
private:
    Instance() = default;
    bool setup(double rate, int maxFrames, std::string &log);
    void *lib = nullptr;
    void *bundle = nullptr;
    IPluginFactory *factory = nullptr;
    Vst::IComponent *comp = nullptr;
    Vst::IAudioProcessor *proc = nullptr;
    Vst::IEditController *ctl = nullptr;
    bool separate = false;
    Events *events = nullptr, *sent = nullptr;
    bool offline = false;
    double sampleRate = 48000;
    int blockSize = 1024;
    Changes *changes = nullptr;
    Context *context = nullptr;
    Vst::ProcessContext time{};
    std::vector<Vst::AudioBusBuffers> inBus, outBus;
    std::vector<std::vector<float *>> inPtr, outPtr;
    std::vector<float> silence, trash;
    std::vector<int64_t> midiMap;
};
}
