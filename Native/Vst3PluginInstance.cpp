#include "Vst3PluginInstance.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <algorithm>
#include <cstring>
#include <map>

namespace host {
using namespace Steinberg::Vst;

#define REFS uint32 PLUGIN_API addRef() override { return 1000; } uint32 PLUGIN_API release() override { return 1000; }
#define QI(I) tresult PLUGIN_API queryInterface(const TUID iid, void **obj) override { \
    if (FUnknownPrivate::iidEqual(iid, I::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) { *obj = static_cast<I *>(this); addRef(); return kResultOk; } \
    *obj = nullptr; return kNoInterface; }

// JUCE plug-ins connect processor and controller through host-allocated messages.
struct Attributes : IAttributeList {
    std::map<std::string, int64> ints; std::map<std::string, double> floats;
    std::map<std::string, std::vector<TChar>> strings; std::map<std::string, std::vector<char>> blobs;
    QI(IAttributeList) REFS
    tresult PLUGIN_API setInt(AttrID k, int64 v) override { ints[k] = v; return kResultOk; }
    tresult PLUGIN_API getInt(AttrID k, int64 &v) override { auto i = ints.find(k); if (i == ints.end()) return kResultFalse; v = i->second; return kResultOk; }
    tresult PLUGIN_API setFloat(AttrID k, double v) override { floats[k] = v; return kResultOk; }
    tresult PLUGIN_API getFloat(AttrID k, double &v) override { auto i = floats.find(k); if (i == floats.end()) return kResultFalse; v = i->second; return kResultOk; }
    tresult PLUGIN_API setString(AttrID k, const TChar *s) override { size_t n = 0; while (s[n]) n++; strings[k].assign(s, s + n + 1); return kResultOk; }
    tresult PLUGIN_API getString(AttrID k, TChar *s, uint32 bytes) override {
        auto i = strings.find(k); if (i == strings.end() || bytes < sizeof(TChar)) return kResultFalse;
        size_t n = std::min<size_t>(i->second.size(), bytes / sizeof(TChar)); memcpy(s, i->second.data(), n * sizeof(TChar)); s[n - 1] = 0; return kResultOk; }
    tresult PLUGIN_API setBinary(AttrID k, const void *d, uint32 n) override { blobs[k].assign((const char *)d, (const char *)d + n); return kResultOk; }
    tresult PLUGIN_API getBinary(AttrID k, const void *&d, uint32 &n) override { auto i = blobs.find(k); if (i == blobs.end()) return kResultFalse; d = i->second.data(); n = (uint32)i->second.size(); return kResultOk; }
};

struct Message : IMessage {
    std::atomic<uint32> refs{1}; std::string id; Attributes attrs;
    QI(IMessage)
    uint32 PLUGIN_API addRef() override { return ++refs; }
    uint32 PLUGIN_API release() override { uint32 r = --refs; if (!r) delete this; return r; }
    FIDString PLUGIN_API getMessageID() override { return id.c_str(); }
    void PLUGIN_API setMessageID(FIDString s) override { id = s ? s : ""; }
    IAttributeList *PLUGIN_API getAttributes() override { return &attrs; }
};

struct Instance::Context : IHostApplication, IComponentHandler {
    Instance *owner;
    tresult PLUGIN_API queryInterface(const TUID iid, void **obj) override {
        if (FUnknownPrivate::iidEqual(iid, IComponentHandler::iid)) { *obj = static_cast<IComponentHandler *>(this); return kResultOk; }
        if (FUnknownPrivate::iidEqual(iid, IHostApplication::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) { *obj = static_cast<IHostApplication *>(this); return kResultOk; }
        *obj = nullptr; return kNoInterface; }
    REFS
    tresult PLUGIN_API getName(String128 n) override { const char *s = "Vst3Host"; int i = 0; for (; s[i]; i++) n[i] = s[i]; n[i] = 0; return kResultOk; }
    tresult PLUGIN_API createInstance(TUID cid, TUID, void **obj) override {
        if (FUnknownPrivate::iidEqual(cid, IMessage::iid)) { *obj = static_cast<IMessage *>(new Message); return kResultOk; }
        if (FUnknownPrivate::iidEqual(cid, IAttributeList::iid)) { static Attributes shared; *obj = static_cast<IAttributeList *>(&shared); return kResultOk; }
        *obj = nullptr; return kResultFalse; }
    tresult PLUGIN_API beginEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API performEdit(ParamID id, ParamValue v) override { if (owner->onEdit) owner->onEdit(id, v); return kResultOk; }
    tresult PLUGIN_API endEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API restartComponent(int32 flags) override { if (owner->onRestart) owner->onRestart(flags); return kResultOk; }
};

struct Instance::Events : IEventList {
    Event list[512]; int32 n = 0;
    QI(IEventList) REFS
    int32 PLUGIN_API getEventCount() override { return n; }
    tresult PLUGIN_API getEvent(int32 i, Event &e) override { if (i < 0 || i >= n) return kResultFalse; e = list[i]; return kResultOk; }
    tresult PLUGIN_API addEvent(Event &e) override { if (n >= 512) return kResultFalse; list[n++] = e; return kResultOk; }
};

struct Queue : IParamValueQueue {
    ParamID id = 0; int32 n = 0; int32 off[32]; ParamValue val[32];
    QI(IParamValueQueue) REFS
    ParamID PLUGIN_API getParameterId() override { return id; }
    int32 PLUGIN_API getPointCount() override { return n; }
    tresult PLUGIN_API getPoint(int32 i, int32 &o, ParamValue &v) override { if (i < 0 || i >= n) return kResultFalse; o = off[i]; v = val[i]; return kResultOk; }
    tresult PLUGIN_API addPoint(int32 o, ParamValue v, int32 &i) override { i = n < 32 ? n++ : 31; off[i] = o; val[i] = v; return kResultOk; }
};

struct Instance::Changes : IParameterChanges {
    static const int32 kMost = 512;
    Queue q[kMost]; int32 n = 0;
    QI(IParameterChanges) REFS
    int32 PLUGIN_API getParameterCount() override { return n; }
    IParamValueQueue *PLUGIN_API getParameterData(int32 i) override { return i >= 0 && i < n ? &q[i] : nullptr; }
    IParamValueQueue *PLUGIN_API addParameterData(const ParamID &id, int32 &i) override {
        for (i = 0; i < n; i++) if (q[i].id == id) return &q[i];
        if (n >= kMost) return nullptr;
        i = n; q[n].id = id; q[n].n = 0; return &q[n++]; }
};

struct Stream : IBStream {
    std::vector<uint8_t> d; int64 pos = 0;
    QI(IBStream) REFS
    tresult PLUGIN_API read(void *b, int32 n, int32 *done) override {
        int32 k = (int32)std::max<int64>(0, std::min<int64>(n, (int64)d.size() - pos));
        if (k) memcpy(b, d.data() + pos, k); pos += k; if (done) *done = k; return kResultOk; }
    tresult PLUGIN_API write(void *b, int32 n, int32 *done) override {
        if (n < 0) return kInvalidArgument; if (pos + n > (int64)d.size()) d.resize(pos + n);
        if (n) memcpy(d.data() + pos, b, n); pos += n; if (done) *done = n; return kResultOk; }
    tresult PLUGIN_API seek(int64 p, int32 mode, int64 *res) override {
        int64 t = mode == kIBSeekSet ? p : mode == kIBSeekCur ? pos + p : (int64)d.size() + p;
        if (t < 0) return kInvalidArgument; pos = t; if (res) *res = pos; return kResultOk; }
    tresult PLUGIN_API tell(int64 *p) override { if (p) *p = pos; return kResultOk; }
};

Instance *Instance::load(const std::string &binary, const std::string &dir, double rate, int maxFrames, std::string &log) {
    void *lib = dlopen(binary.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!lib) { const char *e = dlerror(); log += std::string("dlopen: ") + (e ? e : "unknown") + "\n"; return nullptr; }
    auto *self = new Instance; self->lib = lib;
    typedef bool (*Entry)(CFBundleRef);
    if (auto entry = (Entry)dlsym(lib, "bundleEntry")) {
        CFURLRef u = CFURLCreateFromFileSystemRepresentation(nullptr, (const UInt8 *)dir.c_str(), dir.size(), true);
        self->bundle = (void *)CFBundleCreate(nullptr, u); CFRelease(u);
        if (!self->bundle || !entry((CFBundleRef)self->bundle)) { log += "bundleEntry failed\n"; delete self; return nullptr; }
    }
    typedef IPluginFactory *(*Get)();
    auto get = (Get)dlsym(lib, "GetPluginFactory");
    if (!get || !(self->factory = get())) { log += "GetPluginFactory missing\n"; delete self; return nullptr; }
    if (!self->setup(rate, maxFrames, log)) { delete self; return nullptr; }
    log += "plug-in ready\n";
    return self;
}

bool Instance::setup(double rate, int maxFrames, std::string &log) {
    context = new Context; context->owner = this; events = new Events; sent = new Events; changes = new Changes;
    sampleRate = rate; blockSize = maxFrames;
    auto *app = static_cast<IHostApplication *>(context);
    for (int32 i = 0; i < factory->countClasses() && !comp; i++) {
        PClassInfo ci;
        if (factory->getClassInfo(i, &ci) == kResultOk && !strcmp(ci.category, kVstAudioEffectClass))
            factory->createInstance(ci.cid, IComponent::iid, (void **)&comp);
    }
    if (!comp || comp->initialize(app) != kResultOk) { log += "no usable audio component\n"; return false; }
    if (comp->queryInterface(IAudioProcessor::iid, (void **)&proc) != kResultOk) { log += "no IAudioProcessor\n"; return false; }
    if (comp->queryInterface(IEditController::iid, (void **)&ctl) != kResultOk) {
        TUID cid;
        if (comp->getControllerClassId(cid) == kResultOk) factory->createInstance(cid, IEditController::iid, (void **)&ctl);
        if (ctl) { separate = true; ctl->initialize(app); }
    }
    if (ctl) {
        ctl->setComponentHandler(context);
        IConnectionPoint *a = nullptr, *b = nullptr;
        comp->queryInterface(IConnectionPoint::iid, (void **)&a);
        ctl->queryInterface(IConnectionPoint::iid, (void **)&b);
        if (separate && a && b) { a->connect(b); b->connect(a); }
        if (a) a->release();
        if (b) b->release();
        Stream s; if (comp->getState(&s) == kResultOk) { s.pos = 0; ctl->setComponentState(&s); }
    }
    int32 ni = comp->getBusCount(kAudio, kInput), no = comp->getBusCount(kAudio, kOutput);
    std::vector<SpeakerArrangement> ia(ni, SpeakerArr::kStereo), oa(no, SpeakerArr::kStereo);
    proc->setBusArrangements(ia.data(), ni, oa.data(), no);
    silence.assign(maxFrames, 0); trash.assign(maxFrames, 0);
    auto build = [&](BusDirection dir, int32 count, std::vector<AudioBusBuffers> &bus, std::vector<std::vector<float *>> &ptr) {
        bus.resize(count); ptr.resize(count);
        for (int32 i = 0; i < count; i++) {
            SpeakerArrangement arr = SpeakerArr::kStereo; proc->getBusArrangement(dir, i, arr);
            ptr[i].assign(SpeakerArr::getChannelCount(arr), dir == kInput ? silence.data() : trash.data());
            bus[i].numChannels = (int32)ptr[i].size(); bus[i].silenceFlags = 0; bus[i].channelBuffers32 = ptr[i].data();
            comp->activateBus(kAudio, dir, i, i == 0);
        }
    };
    build(kInput, ni, inBus, inPtr); build(kOutput, no, outBus, outPtr);
    if (comp->getBusCount(kEvent, kInput) > 0) comp->activateBus(kEvent, kInput, 0, true);
    if (comp->getBusCount(kEvent, kOutput) > 0) comp->activateBus(kEvent, kOutput, 0, true);
    ProcessSetup ps{kRealtime, kSample32, (int32)maxFrames, rate};
    if (proc->setupProcessing(ps) != kResultOk) { log += "setupProcessing refused\n"; return false; }
    // Tempo-synced delays and LFOs read this; some plug-ins also assume it is always there.
    time.sampleRate = rate; time.tempo = 120; time.timeSigNumerator = 4; time.timeSigDenominator = 4;
    time.state = ProcessContext::kTempoValid | ProcessContext::kTimeSigValid | ProcessContext::kContTimeValid;
    comp->setActive(true); proc->setProcessing(true);
    midiMap.assign(16 * 130, -1);
    IMidiMapping *mm = nullptr;
    if (ctl && ctl->queryInterface(IMidiMapping::iid, (void **)&mm) == kResultOk) {
        for (int ch = 0; ch < 16; ch++) for (int cc = 0; cc < 130; cc++) {
            ParamID id; if (mm->getMidiControllerAssignment(0, ch, cc, id) == kResultOk) midiMap[ch * 130 + cc] = id; }
        mm->release();
    }
    return true;
}

bool Instance::event(const Msg &m, Msg *moved) {
    int32 index;
    auto param = [&](ParamID id, double v) { if (auto *q = changes->addParameterData(id, index)) q->addPoint(m.offset, v, index); };
    if (!m.midi) { param(m.id, m.value); return false; }
    int status = m.bytes[0] & 0xF0, ch = m.bytes[0] & 0x0F, d1 = m.bytes[1] & 127, d2 = m.bytes[2] & 127;
    Event e{}; e.sampleOffset = m.offset;
    if (status == 0x90 && d2) {
        e.type = Event::kNoteOnEvent; e.noteOn.channel = ch; e.noteOn.pitch = d1; e.noteOn.velocity = d2 / 127.f; e.noteOn.noteId = -1; events->addEvent(e);
    } else if (status == 0x80 || status == 0x90) {
        e.type = Event::kNoteOffEvent; e.noteOff.channel = ch; e.noteOff.pitch = d1; e.noteOff.velocity = d2 / 127.f; e.noteOff.noteId = -1; events->addEvent(e);
    } else {
        int cc = -1;
        if (status == 0xB0) cc = d1; else if (status == 0xD0) cc = kAfterTouch; else if (status == 0xE0) cc = kPitchBend;
        if (cc < 0 || midiMap[ch * 130 + cc] < 0) return false;
        double v = status == 0xE0 ? (d1 | (d2 << 7)) / 16383.0 : (status == 0xD0 ? d1 : d2) / 127.0;
        param((ParamID)midiMap[ch * 130 + cc], v);
        if (moved) *moved = {false, (uint32_t)midiMap[ch * 130 + cc], v, {0, 0, 0}, m.offset};
        return true;
    }
    return false;
}

void Instance::transport(const Transport &t) {
    time.tempo = t.tempo; time.timeSigNumerator = t.numerator; time.timeSigDenominator = t.denominator;
    time.projectTimeMusic = t.beat; time.barPositionMusic = t.barBeat;
    time.cycleStartMusic = t.cycleStart; time.cycleEndMusic = t.cycleEnd;
    time.projectTimeSamples = (TSamples)t.samplePosition;
    time.state = ProcessContext::kTempoValid | ProcessContext::kTimeSigValid | ProcessContext::kContTimeValid |
        ProcessContext::kProjectTimeMusicValid | ProcessContext::kBarPositionValid | ProcessContext::kCycleValid |
        (t.playing ? ProcessContext::kPlaying : 0) | (t.recording ? ProcessContext::kRecording : 0) |
        (t.cycling ? ProcessContext::kCycleActive : 0);
}

void Instance::process(float **in, float **side, float *(*out)[2], int buses, int frames) {
    for (size_t b = 0; b < inPtr.size(); b++) {
        float **from = b == 0 ? in : b == 1 ? side : nullptr;
        for (size_t c = 0; c < inPtr[b].size(); c++) inPtr[b][c] = from && c < 2 ? from[c] : silence.data();
    }
    for (size_t b = 0; b < outPtr.size(); b++) for (size_t c = 0; c < outPtr[b].size(); c++)
        outPtr[b][c] = ((int)b < buses && c < 2) ? out[b][c] : trash.data();
    sent->n = 0;
    ProcessData d{};
    d.outputEvents = sent;
    d.processMode = offline ? kOffline : kRealtime; d.symbolicSampleSize = kSample32; d.numSamples = frames;
    d.numInputs = (int32)inBus.size(); d.numOutputs = (int32)outBus.size();
    d.inputs = inBus.data(); d.outputs = outBus.data();
    d.inputEvents = events; d.inputParameterChanges = changes;
    d.processContext = &time;
    proc->process(d);
    for (size_t b = 0; b < outPtr.size() && (int)b < buses; b++)  // a mono output is heard on both sides
        if (outPtr[b].size() == 1) memcpy(out[b][1], out[b][0], frames * sizeof(float));
    time.continousTimeSamples += frames;
    events->n = 0; changes->n = 0;
}

std::vector<uint8_t> Instance::componentState() const { Stream s; comp->getState(&s); return s.d; }
std::vector<uint8_t> Instance::controllerState() const { Stream s; if (ctl) ctl->getState(&s); return s.d; }
void Instance::restore(const std::vector<uint8_t> &c, const std::vector<uint8_t> &k) {
    Stream a; a.d = c; comp->setState(&a);
    if (!ctl) return;
    a.pos = 0; ctl->setComponentState(&a);
    Stream b; b.d = k; if (!k.empty()) ctl->setState(&b);
}

bool Instance::full() const { return events->n >= 480 || changes->n >= Changes::kMost - 8; }
void Instance::drop() { events->n = 0; changes->n = 0; }
int Instance::midiCount() const { return sent->n; }
int Instance::midiAt(int i, uint8_t b[3], int32 &offset) const {
    const Event &e = sent->list[i];
    offset = e.sampleOffset;
    auto byte = [](double v) { return (uint8_t)std::max(0.0, std::min(127.0, v)); };
    if (e.type == Event::kNoteOnEvent) {
        b[0] = 0x90 | (e.noteOn.channel & 15); b[1] = e.noteOn.pitch & 127; b[2] = byte(e.noteOn.velocity * 127 + 0.5); return 3;
    }
    if (e.type == Event::kNoteOffEvent) {
        b[0] = 0x80 | (e.noteOff.channel & 15); b[1] = e.noteOff.pitch & 127; b[2] = byte(e.noteOff.velocity * 127 + 0.5); return 3;
    }
    if (e.type == Event::kPolyPressureEvent) {
        b[0] = 0xA0 | (e.polyPressure.channel & 15); b[1] = e.polyPressure.pitch & 127; b[2] = byte(e.polyPressure.pressure * 127 + 0.5); return 3;
    }
    if (e.type != Event::kLegacyMIDICCOutEvent) return 0;
    const auto &m = e.midiCCOut;
    uint8_t ch = m.channel & 15, value = m.value & 127, second = m.value2 & 127;
    if (m.controlNumber < 128) { b[0] = 0xB0 | ch; b[1] = m.controlNumber; b[2] = value; return 3; }
    if (m.controlNumber == kAfterTouch) { b[0] = 0xD0 | ch; b[1] = value; return 2; }
    if (m.controlNumber == kPitchBend) { b[0] = 0xE0 | ch; b[1] = value; b[2] = second; return 3; }
    if (m.controlNumber == kCtrlProgramChange) { b[0] = 0xC0 | ch; b[1] = value; return 2; }
    if (m.controlNumber == kCtrlPolyPressure) { b[0] = 0xA0 | ch; b[1] = value; b[2] = second; return 3; }
    return 0;
}

void Instance::activate(bool input, int bus) {
    BusDirection dir = input ? kInput : kOutput;
    if (bus >= comp->getBusCount(kAudio, dir)) return;
    proc->setProcessing(false); comp->setActive(false);
    comp->activateBus(kAudio, dir, bus, true);
    comp->setActive(true); proc->setProcessing(true);
}

void Instance::setOffline(bool on) {
    if (offline == on) return;
    offline = on;
    reconfigure(sampleRate, blockSize);
}

bool Instance::reconfigure(double rate, int maxFrames) {
    proc->setProcessing(false); comp->setActive(false);
    sampleRate = rate; blockSize = maxFrames;
    silence.assign(maxFrames, 0); trash.assign(maxFrames, 0);
    ProcessSetup ps{offline ? kOffline : kRealtime, kSample32, (int32)maxFrames, rate};
    time.sampleRate = rate;
    bool ok = proc->setupProcessing(ps) == kResultOk;
    comp->setActive(true); proc->setProcessing(true);
    return ok;
}

Instance::~Instance() {
    if (proc) proc->setProcessing(false);
    if (comp) comp->setActive(false);
    if (ctl) { ctl->setComponentHandler(nullptr); if (separate) ctl->terminate(); ctl->release(); }
    if (proc) proc->release();
    if (comp) { comp->terminate(); comp->release(); }
    if (factory) factory->release();
    // The image stays loaded: Objective-C classes inside it cannot be safely unloaded.
    if (bundle) CFRelease((CFBundleRef)bundle);
    delete events; delete sent; delete changes; delete context;
}
}
