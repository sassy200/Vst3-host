#import "HostAudioUnit.h"
#import <AVFoundation/AVFoundation.h>
#include "Vst3PluginInstance.h"
#include "pluginterfaces/gui/iplugview.h"
#include <os/proc.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <unistd.h>
#include <mutex>
#include <thread>

extern "C" int csops(pid_t, unsigned int, void *, size_t);

namespace {
// JUCE ties itself to the thread that first loads it, so plug-ins are only loaded on the main thread.
void OnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}
// The last steps are kept on disk so they can still be read after the extension crashes.
void Mark(NSString *step) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    @synchronized (d) {
        NSMutableArray *steps = [([d stringArrayForKey:@"steps"] ?: @[]) mutableCopy];
        [steps addObject:step];
        while (steps.count > 40) [steps removeObjectAtIndex:0];
        [d setObject:steps forKey:@"steps"];
        [d synchronize];
    }
}
void Crashed(NSException *x) {
    Mark([NSString stringWithFormat:@"CRASH: %@: %@\n%@", x.name, x.reason,
          [[x.callStackSymbols subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)12, x.callStackSymbols.count))] componentsJoinedByString:@"\n"]]);
}
// A plug-in that crashes outright raises no exception, only a signal. Write where it happened to a
// file that the next launch puts in the diagnostics, then let the crash carry on as before.
const int kSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE};
struct sigaction previousActions[NSIG];
char crashFile[1024];
void OnSignal(int sig, siginfo_t *, void *context) {
    int fd = open(crashFile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        char line[] = "signal 00\n";
        line[7] = '0' + sig / 10 % 10; line[8] = '0' + sig % 10;
        write(fd, line, sizeof line - 1);
#if defined(__arm64__)
        void *pc = (void *)arm_thread_state64_get_pc(((ucontext_t *)context)->uc_mcontext->__ss);
        backtrace_symbols_fd(&pc, 1, fd);
#endif
        void *frames[32];
        backtrace_symbols_fd(frames, backtrace(frames, 32), fd);
        close(fd);
    }
    // Returning repeats a fault under the earlier handler, so the system's own report is unchanged.
    sigaction(sig, &previousActions[sig], nullptr);
    if (sig == SIGABRT) raise(sig);
}
// Called again before each plug-in step, since plug-ins may install handlers of their own.
void WatchCrashes() {
    for (int sig : kSignals) {
        struct sigaction now {};
        sigaction(sig, nullptr, &now);
        if ((now.sa_flags & SA_SIGINFO) && now.sa_sigaction == OnSignal) continue;
        previousActions[sig] = now;
        struct sigaction ours {};
        ours.sa_sigaction = OnSignal;
        ours.sa_flags = SA_SIGINFO;
        sigaction(sig, &ours, nullptr);
    }
}
// The last crash, kept until there is another.
NSString *LastCrash() {
    NSString *path = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                      stringByAppendingPathComponent:@"last-crash.txt"];
    strlcpy(crashFile, path.fileSystemRepresentation, sizeof crashFile);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (text) {
        NSDate *when = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileModificationDate;
        [d setObject:[NSString stringWithFormat:@"%@\n%@", when, text] forKey:@"lastCrash"];
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
    }
    return [d stringForKey:@"lastCrash"] ?: @"none recorded";
}
// If the main thread stops answering, record where it is stuck: a frozen plug-in cannot report itself.
void ReportStall(thread_t thread) {
#if defined(__arm64__)
    uintptr_t frames[24];
    int n = 0;
    // Nothing here may allocate or lock while the thread is suspended: it may hold that lock.
    if (thread_suspend(thread) != KERN_SUCCESS) return;
    arm_thread_state64_t s;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&s, &count) == KERN_SUCCESS) {
        frames[n++] = arm_thread_state64_get_pc(s);
        frames[n++] = arm_thread_state64_get_lr(s);
        uintptr_t fp = arm_thread_state64_get_fp(s);
        while (fp && n < 24) {
            uintptr_t pair[2];
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), fp, sizeof pair, (vm_address_t)pair, &got) != KERN_SUCCESS) break;
            frames[n++] = pair[1];
            if (pair[0] <= fp) break;
            fp = pair[0];
        }
    }
    thread_resume(thread);
    NSMutableString *out = [NSMutableString stringWithString:@"HANG: main thread stuck for 8 s at"];
    for (int i = 0; i < n; i++) {
        Dl_info info = {};
        if (!dladdr((const void *)frames[i], &info) || !info.dli_fname) continue;
        const char *image = strrchr(info.dli_fname, '/');
        [out appendFormat:@"\n%s %s +%lu", image ? image + 1 : info.dli_fname, info.dli_sname ?: "?",
            (unsigned long)(frames[i] - (uintptr_t)(info.dli_saddr ?: info.dli_fbase))];
    }
    Mark(out);
#endif
}
void WatchMainThread() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            thread_t main = mach_thread_self();
            static std::atomic<bool> waiting{false};
            static int missed = 0;
            static dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
            dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, NSEC_PER_SEC / 10);
            dispatch_source_set_event_handler(timer, ^{
                if (waiting) { if (++missed == 4) ReportStall(main); return; }
                missed = 0;
                waiting = true;
                dispatch_async(dispatch_get_main_queue(), ^{ waiting = false; });
            });
            dispatch_resume(timer);
        });
    });
}
static std::atomic<int> gGot{0}, gApplied{0};
static uint32_t gLastID; static double gLastValue;
static const int kOutputs = 8;  // instruments: the main pair and seven more
struct Engine {
    // Work the audio thread leaves for the main thread.
    host::Ring automation;                  // what the DAW automated, for the plug-in's window to show
    std::atomic<bool> asked{false};         // a visit to the main thread is already on its way
    dispatch_block_t visit = nil;
    std::atomic<uint32_t> outputsUsed{1};   // one bit for each output the DAW has asked for
    std::atomic<bool> sideHeard{false}, offline{false}, restoring{false};
    void ask() {
        if (visit && !asked.exchange(true)) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 30), dispatch_get_main_queue(), visit);
    }
    // One processing run serves every output the DAW asks for at the same moment.
    double servedTime = -1;
    AUAudioFrameCount servedFrames = 0;
    uint32_t served = 0;
    UInt32 inputChannels = 2;
    AUMIDIOutputEventBlock midiOut = nil;   // set while the lock is held
    std::atomic<bool> busy{false};
    std::atomic<float> load{0};
    std::atomic<double> rate{48000};
    std::atomic<uint32_t> frames{0};
    std::atomic<uint64_t> rendered{0};  // mach time of the last buffer
    std::atomic<double> tempo{120}, heard{120};  // ours, and what the plug-in was last told
    std::atomic<bool> hostTempo{false}, bypass{false};
    AUHostMusicalContextBlock musical = nil;    // both set while the lock is held
    AUHostTransportStateBlock moving = nil;
    // Audio thread.
    void time(host::Instance *p) {
        host::Instance::Transport t{};
        double numerator = 4;
        NSInteger denominator = 4, toNextBeat = 0;
        bool known = musical && musical(&t.tempo, &numerator, &denominator, &t.beat, &toNextBeat, &t.barBeat) && t.tempo > 0;
        hostTempo.store(known);
        if (!known) { p->tempo(tempo.load()); heard.store(tempo.load()); return; }
        heard.store(t.tempo);
        t.numerator = (int)numerator; t.denominator = (int)denominator;
        AUHostTransportStateFlags f = 0;
        if (moving && moving(&f, &t.samplePosition, &t.cycleStart, &t.cycleEnd)) {
            t.playing = f & AUHostTransportStateMoving;
            t.recording = f & AUHostTransportStateRecording;
            t.cycling = f & AUHostTransportStateCycling;
        }
        p->transport(t);
    }
    double secondsPerTick = 0;
    host::Instance *plugin = nullptr;
    host::Ring ring;
    std::mutex producers;
    std::vector<float> in[2], side[2], out[kOutputs][2];
    void lock() { while (busy.exchange(true, std::memory_order_acquire)) std::this_thread::yield(); }
    void unlock() { busy.store(false, std::memory_order_release); }
    void push(host::Msg m) { std::lock_guard<std::mutex> g(producers); ring.push(m); }
};
struct Frame : Steinberg::IPlugFrame {
    __weak UIView *holder;
    Steinberg::tresult PLUGIN_API queryInterface(const Steinberg::TUID, void **obj) override { *obj = nullptr; return Steinberg::kNoInterface; }
    Steinberg::uint32 PLUGIN_API addRef() override { return 1000; }
    Steinberg::uint32 PLUGIN_API release() override { return 1000; }
    Steinberg::tresult PLUGIN_API resizeView(Steinberg::IPlugView *v, Steinberg::ViewRect *r) override {
        UIView *h = holder;
        h.bounds = CGRectMake(0, 0, r->getWidth(), r->getHeight());
        [h.superview setNeedsLayout];
        v->onSize(r);
        return Steinberg::kResultTrue;
    }
};
}

@implementation HostAudioUnit {
    Engine _engine;
    Frame _frame;
    Steinberg::IPlugView *_view;
    UIView *_holder;
    AUAudioUnitBus *_inBus, *_sideBus, *_outBus;
    uint32_t _activeOutputs;
    BOOL _activeSide;
    AUAudioUnitBusArray *_inArray, *_outArray;
    AUParameterTree *_tree;
    NSMutableString *_log;
    NSString *_path;
    NSString *_history;
    NSDictionary *_pending;  // saved project state that is still waiting to be restored
    NSDictionary *_kept;     // saved settings we could not apply; written back so a save does not lose them
    double _loadedRate;
    AUAudioFrameCount _loadedFrames;
    BOOL _effect;
    NSString *_crash;
}
- (double)tempo { return _engine.tempo.load(); }
- (void)setTempo:(double)bpm { _engine.tempo.store(MIN(MAX(bpm, 20), 300)); }
// Hosts need these to line this track up with the others and to render reverb tails to the end.
- (NSTimeInterval)latency {
    host::Instance *p = _engine.plugin;
    return p ? p->latencySamples() / _outBus.format.sampleRate : 0;
}
- (NSTimeInterval)tailTime {
    host::Instance *p = _engine.plugin;
    if (!p) return 0;
    uint32_t n = p->tailSamples();
    return n == 0xFFFFFFFF ? 30 : n / _outBus.format.sampleRate;  // "infinite" tails get a long one
}
- (BOOL)shouldBypassEffect { return _engine.bypass.load(); }
- (void)setShouldBypassEffect:(BOOL)on { _engine.bypass.store(_effect && on); }
// A DAW exporting a song says so: plug-ins may then take their time and do their best.
- (void)setRenderingOffline:(BOOL)on {
    [super setRenderingOffline:on];
    _engine.offline.store(on);
    _engine.lock();
    if (_engine.plugin) _engine.plugin->setOffline(on);
    _engine.unlock();
}
- (NSArray<NSString *> *)MIDIOutputNames { return @[@"MIDI Out"]; }
- (BOOL)shouldChangeToFormat:(AVAudioFormat *)format forBus:(AUAudioUnitBus *)bus {
    return format.channelCount == 1 || format.channelCount == 2;
}
// On the main thread, a moment after the audio thread asked.
- (void)visit {
    _engine.asked.store(false);
    host::Msg m;
    Steinberg::Vst::IEditController *c = _engine.plugin ? _engine.plugin->controller() : nullptr;
    while (_engine.automation.pop(m)) if (c) {
        c->setParamNormalized(m.id, m.value); gApplied++;
        [_log appendFormat:@"AUTO id=%u set=%.2f now=%.2f;", m.id, m.value, c->getParamNormalized(m.id)];
    }
    [_log appendFormat:@"AUTO got=%d applied=%d;", gGot.load(), gApplied.load()];
    if (!_engine.plugin) return;
    uint32_t wanted = _engine.outputsUsed.load() & ~_activeOutputs;
    BOOL side = _engine.sideHeard.load() && !_activeSide;
    if (!wanted && !side) return;
    _engine.lock();
    for (int b = 1; b < kOutputs; b++) if (wanted & (1u << b)) _engine.plugin->activate(false, b);
    if (side) _engine.plugin->activate(true, 1);
    _engine.unlock();
    _activeOutputs |= wanted;
    [_log appendFormat:@"SWITCHED outputs=%u side=%d;", wanted, side];
    _activeSide |= side;
}
// Lets the host app save and list its own presets for this unit.
- (BOOL)supportsUserPresets { return YES; }
- (void)allNotesOff {
    for (int note = 0; note < 128; note++) _engine.push({true, 0, 0, {0x80, (uint8_t)note, 0}, 0});
    [self sendMIDI:0xB0 data1:64 data2:0];   // sustain pedal up
    [self sendMIDI:0xB0 data1:123 data2:0];  // all notes off
}
- (void)reset { [super reset]; [self allNotesOff]; }

- (instancetype)initWithComponentDescription:(AudioComponentDescription)d options:(AudioComponentInstantiationOptions)o error:(NSError **)e {
    if (!(self = [super initWithComponentDescription:d options:o error:e])) return nil;
    _effect = d.componentType == kAudioUnitType_Effect;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    _engine.secondsPerTick = 1e-9 * timebase.numer / timebase.denom;
    _log = [NSMutableString string];
    _history = [[NSUserDefaults.standardUserDefaults stringArrayForKey:@"steps"] componentsJoinedByString:@"\n"] ?: @"none";
    NSSetUncaughtExceptionHandler(&Crashed);
    _crash = LastCrash();
    WatchCrashes();
    WatchMainThread();
    // Surge looks for its factory presets here. They sit in the app, which the extensions are inside.
    NSString *app = NSBundle.mainBundle.bundlePath;
    if ([app.pathExtension isEqualToString:@"appex"]) app = app.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *surge = [app stringByAppendingPathComponent:@"SurgeData"];
    if ([NSFileManager.defaultManager fileExistsAtPath:surge]) setenv("SURGE_DATA_HOME", surge.fileSystemRepresentation, 1);
    // Files a Mac installer would put in Application Support, such as VOCALETTE's voice models, also sit in
    // the app. Link them into place, again each time because the app's path changes when it is reinstalled.
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *shipped = [app stringByAppendingPathComponent:@"SupportData"];
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    for (NSString *item in [files enumeratorAtPath:shipped].allObjects) {
        if (item.pathComponents.count != 3) continue;  // maker / product / folder
        NSString *link = [support stringByAppendingPathComponent:item];
        [files createDirectoryAtPath:link.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
        if ([files destinationOfSymbolicLinkAtPath:link error:NULL]) [files removeItemAtPath:link error:NULL];
        [files createSymbolicLinkAtPath:link withDestinationPath:[shipped stringByAppendingPathComponent:item] error:NULL];
    }
    Mark([NSString stringWithFormat:@"--- started %@", [NSDate date]]);
    // VOCALETTE looks here before anywhere else, so it need not depend on the links above.
    NSString *voices = [shipped stringByAppendingPathComponent:@"13x Audio/VOCALETTE"];
    BOOL haveVoices = [files fileExistsAtPath:[voices stringByAppendingPathComponent:@"models"]];
    if (haveVoices) setenv("LARK_RESOURCES", voices.fileSystemRepresentation, 1);
    AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    NSMutableArray<AUAudioUnitBus *> *outputs = [NSMutableArray array];
    for (int b = 0; b < (_effect ? 1 : kOutputs); b++) {
        AUAudioUnitBus *bus = [[AUAudioUnitBus alloc] initWithFormat:f error:e];
        bus.name = b ? [NSString stringWithFormat:@"Output %d", b + 1] : @"Main";
        [outputs addObject:bus];
    }
    _outBus = outputs.firstObject;
    _inBus = [[AUAudioUnitBus alloc] initWithFormat:f error:e];
    _inBus.name = @"Main";
    _sideBus = [[AUAudioUnitBus alloc] initWithFormat:f error:e];
    _sideBus.name = @"Sidechain";
    _outArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:outputs];
    _inArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:_effect ? @[_inBus, _sideBus] : @[]];
    __weak HostAudioUnit *weak = self;
    _engine.visit = ^{ [weak visit]; };
    _tree = [AUParameterTree createTreeWithChildren:@[]];
    self.maximumFramesToRender = 1024;
    uint32_t flags = 0; csops(getpid(), 0, &flags, sizeof flags);
    [_log appendFormat:@"VOCALETTE voice models: %@\n", haveVoices ? @"in this build" : @"not in this build"];
    [_log appendFormat:@"free memory %lu MB, debugger/JIT flag %@\n", (unsigned long)(os_proc_available_memory() >> 20), (flags & 0x10000000) ? @"on" : @"off"];
    return self;
}
- (void)dealloc {
    Steinberg::IPlugView *view = _view;
    UIView *holder = _holder;
    host::Instance *plugin = _engine.plugin;
    if (view) view->setFrame(nullptr);  // _frame goes away with this object
    dispatch_block_t tearDown = ^{
        if (view) { view->removed(); view->release(); }
        [holder removeFromSuperview];
        delete plugin;
    };
    // Never wait for the main thread here: the host may be blocking it.
    if (NSThread.isMainThread) tearDown(); else dispatch_async(dispatch_get_main_queue(), tearDown);
}
- (AUAudioUnitBusArray *)inputBusses { return _inArray; }
- (AUAudioUnitBusArray *)outputBusses { return _outArray; }
- (NSArray<NSNumber *> *)channelCapabilities { return _effect ? @[@2, @2, @1, @2, @1, @1] : @[@0, @2, @0, @1]; }
- (AUParameterTree *)parameterTree { return _tree; }
- (NSString *)diagnostics { return [NSString stringWithFormat:@"LAST CRASH\n%@\n\nEARLIER STEPS\n%@\n\nNOW\n%@", _crash, _history, _log]; }
- (NSString *)pluginPath { return _path; }
- (HostTelemetry)telemetry {
    uint64_t last = _engine.rendered.load();
    bool running = last && (mach_absolute_time() - last) * _engine.secondsPerTick < 1;
    uint32_t frames = _engine.frames.load();
    return (HostTelemetry){running ? _engine.load.load() : 0, _outBus.format.sampleRate,
                           frames ?: (uint32_t)self.maximumFramesToRender, running,
                           _engine.plugin && running ? _engine.heard.load() : _engine.tempo.load(),
                           running && _engine.hostTempo.load()};
}
- (void)note:(NSString *)step { Mark(step); }

// tilr's FILT-R, GATE-12, TIME-12 and REEV-R leave a listener behind in a window that has been thrown
// away, and crash the next time the grid changes (as a turn of the mouse wheel does). Their window is
// made once and only taken off the screen.
- (BOOL)keepsEditor {
    for (NSString *name in @[@"VST_FILT", @"VST_GATE12", @"VST_GATE-12", @"VST_TIME12", @"VST_TIME-12", @"VST_REEV"])
        if ([_path.lastPathComponent hasPrefix:name]) return YES;
    return NO;
}

- (UIView *)openEditor {
    [self closeEditor];
    if (_view && _holder) return _holder;
    Steinberg::Vst::IEditController *c = _engine.plugin ? _engine.plugin->controller() : nullptr;
    if (!c) return nil;
    Mark(@"editor: opening");
    WatchCrashes();
    @try {
        _view = c->createView("editor");
        Steinberg::ViewRect r;
        if (!_view || _view->getSize(&r) != Steinberg::kResultOk) { [_log appendString:@"editor: no view\n"]; [self closeEditor]; return nil; }
        _holder = [[UIView alloc] initWithFrame:CGRectMake(0, 0, r.getWidth(), r.getHeight())];
        _frame.holder = _holder;
        _view->setFrame(&_frame);
        Steinberg::tresult result = _view->attached((__bridge void *)_holder, "NSView");
        // OTT says 4x4 before and after, and puts its real window inside: scaled up to fill the screen, those
        // four points were all there was to see, and all black.
        if (CGRectGetWidth(_holder.bounds) < 16 || CGRectGetHeight(_holder.bounds) < 16) {
            CGSize size = _holder.subviews.firstObject.frame.size;
            if (size.width >= 16 && size.height >= 16) _holder.bounds = CGRectMake(0, 0, size.width, size.height);
        }
        [_log appendFormat:@"editor %dx%d attached=%d subviews=%lu\n", r.getWidth(), r.getHeight(), (int)result, (unsigned long)_holder.subviews.count];
        Mark(@"editor: open");
    } @catch (NSException *x) {
        [_log appendFormat:@"editor exception: %@ %@\n", x.name, x.reason];
        Mark([NSString stringWithFormat:@"editor exception: %@", x.reason]);
        _view = nullptr; _holder = nil;
    }
    return _holder;
}

- (void)closeEditor {
    if (_view && _holder && [self keepsEditor]) { [_holder removeFromSuperview]; return; }
    [self destroyEditor];
}

- (void)destroyEditor {
    if (_view) {
        @try { _view->setFrame(nullptr); _view->removed(); _view->release(); }
        @catch (NSException *x) { [_log appendFormat:@"editor close: %@\n", x.reason]; }
        _view = nullptr;
    }
    [_holder removeFromSuperview];
    _holder = nil;
}

- (BOOL)loadPluginAt:(NSString *)path {
    __block BOOL loaded = NO;
    OnMain(^{ loaded = [self loadOnMainThread:path]; });
    return loaded;
}

- (BOOL)loadOnMainThread:(NSString *)path {
    std::string log;
    NSString *dir = [path stringByDeletingLastPathComponent];
    double rate = _outBus.format.sampleRate;
    AUAudioFrameCount frames = self.maximumFramesToRender;
    Mark([NSString stringWithFormat:@"load: %@ (free %lu MB)", path.lastPathComponent, (unsigned long)(os_proc_available_memory() >> 20)]);
    WatchCrashes();
    host::Instance *next = host::Instance::load(path.fileSystemRepresentation, dir.fileSystemRepresentation, rate, (int)frames, log);
    Mark(next ? @"load: finished" : @"load: failed");
    [_log appendFormat:@"%@: %s", path.lastPathComponent, log.c_str()];
    _loadError = next ? nil : [NSString stringWithFormat:@"%@ did not load. %s", path.lastPathComponent, log.c_str()];
    if (!next) { Mark(_loadError); return NO; }
    [self destroyEditor];
    @synchronized (self) { _kept = nil; }
    _engine.lock();
    // The host may have changed the format while the plug-in was loading.
    if (rate != _outBus.format.sampleRate || frames != self.maximumFramesToRender) {
        rate = _outBus.format.sampleRate;
        frames = self.maximumFramesToRender;
        next->reconfigure(rate, (int)frames);
    }
    host::Instance *old = _engine.plugin;
    next->setOffline(_engine.offline.load());
    _activeOutputs = 1;
    _activeSide = NO;
    _engine.sideHeard.store(false);
    [self willChangeValueForKey:@"latency"];
    [self willChangeValueForKey:@"tailTime"];
    _engine.plugin = next;
    _engine.unlock();
    _engine.ask();  // switch on whatever the DAW is already using
    delete old;
    [self didChangeValueForKey:@"latency"];
    [self didChangeValueForKey:@"tailTime"];
    _path = path;
    _loadedRate = rate;
    _loadedFrames = frames;
    [self rebuildTree];
    Mark(@"load: parameters ready");
    return YES;
}

- (void)rebuildTree {
    using namespace Steinberg::Vst;
    IEditController *c = _engine.plugin ? _engine.plugin->controller() : nullptr;
    NSMutableArray<AUParameter *> *list = [NSMutableArray array];
    for (int i = 0; c && i < c->getParameterCount(); i++) {
        ParameterInfo p{};
        if (c->getParameterInfo(i, p) != Steinberg::kResultOk || (p.flags & (ParameterInfo::kIsReadOnly | ParameterInfo::kIsHidden))) continue;
        size_t n = 0; while (n < 128 && p.title[n]) n++;
        NSString *title = [NSString stringWithCharacters:(const unichar *)p.title length:n];
        AUParameter *a = [AUParameterTree createParameterWithIdentifier:[NSString stringWithFormat:@"p%u", p.id] name:title
            address:p.id min:0 max:1 unit:kAudioUnitParameterUnit_Generic unitName:nil
            flags:kAudioUnitParameterFlag_IsReadable | kAudioUnitParameterFlag_IsWritable valueStrings:nil dependentParameters:nil];
        a.value = c->getParamNormalized(p.id);
        [list addObject:a];
    }
    AUParameterTree *tree = [AUParameterTree createTreeWithChildren:list];
    Engine *engine = &_engine;
    tree.implementorValueObserver = ^(AUParameter *a, AUValue v) {
        engine->push({false, (uint32_t)a.address, v, {0, 0, 0}, 0});
        if (engine->plugin && engine->plugin->controller()) engine->plugin->controller()->setParamNormalized((ParamID)a.address, v);
    };
    tree.implementorValueProvider = ^AUValue(AUParameter *a) {
        IEditController *ec = engine->plugin ? engine->plugin->controller() : nullptr;
        return ec ? (AUValue)ec->getParamNormalized((ParamID)a.address) : 0;
    };
    if (_engine.plugin) {
        __weak HostAudioUnit *weak = self;
        _engine.plugin->onRestart = [weak](int32_t flags) {
            if (!(flags & Steinberg::Vst::kLatencyChanged)) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weak willChangeValueForKey:@"latency"];
                [weak didChangeValueForKey:@"latency"];
            });
        };
        _engine.plugin->onEdit = [engine, weak](uint32_t pid, double v) {
            HostAudioUnit *s = weak;  // `engine` is part of it, and a plug-in can still report while it is being removed
            if (!s) return;
            engine->push({false, pid, v, {0, 0, 0}, 0});
            [[s.parameterTree parameterWithAddress:pid] setValue:(AUValue)v];
        };
    }
    [self willChangeValueForKey:@"parameterTree"];
    _tree = tree;
    [self didChangeValueForKey:@"parameterTree"];
}

- (void)sendMIDI:(uint8_t)status data1:(uint8_t)d1 data2:(uint8_t)d2 {
    _engine.push({true, 0, 0, {status, d1, d2}, 0});
}

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)e {
    Mark(@"audio: starting");
    if (![super allocateRenderResourcesAndReturnError:e]) { Mark(@"audio: refused"); return NO; }
    for (int i = 0; i < 2; i++) {
        _engine.in[i].assign(self.maximumFramesToRender, 0); _engine.side[i].assign(self.maximumFramesToRender, 0);
        for (auto &bus : _engine.out) bus[i].assign(self.maximumFramesToRender, 0);
    }
    // No second load and no waiting for the main thread here: either can stall a project that is reopening.
    _engine.lock();
    if (_engine.plugin && (_loadedRate != _outBus.format.sampleRate || _loadedFrames != self.maximumFramesToRender)) {
        _loadedRate = _outBus.format.sampleRate;
        _loadedFrames = self.maximumFramesToRender;
        if (!_engine.plugin->reconfigure(_loadedRate, (int)_loadedFrames)) Mark(@"audio: format refused by plug-in");
    }
    _engine.musical = self.musicalContextBlock;
    _engine.moving = self.transportStateBlock;
    _engine.midiOut = self.MIDIOutputEventBlock;
    _engine.inputChannels = _effect ? _inBus.format.channelCount : 0;
    _engine.servedTime = -1;
    _engine.unlock();
    _engine.rate.store(_outBus.format.sampleRate);
    Mark(@"audio: ready");
    return YES;
}
- (void)deallocateRenderResources {
    [super deallocateRenderResources];
    _engine.lock();
    for (int i = 0; i < 2; i++) {
        std::vector<float>().swap(_engine.in[i]); std::vector<float>().swap(_engine.side[i]);
        for (auto &bus : _engine.out) std::vector<float>().swap(bus[i]);
    }
    _engine.midiOut = nil;
    _engine.musical = nil;
    _engine.moving = nil;
    _engine.unlock();
}

- (AUInternalRenderBlock)internalRenderBlock {
    Engine *engine = &_engine;
    BOOL effect = _effect;
    int buses = effect ? 1 : kOutputs;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, AUAudioFrameCount frames, NSInteger bus,
                              AudioBufferList *output, const AURenderEvent *event, AURenderPullInputBlock pull) {
        // An export may start before a reopened project's settings are in. It can wait; playing cannot.
        if (engine->offline.load() && engine->restoring.load() && !pthread_main_np()) {
            for (int i = 0; i < 1000 && engine->restoring.load(); i++) usleep(5000);
            engine->restoring.store(false);
        }
        if (engine->busy.exchange(true, std::memory_order_acquire)) {
            for (UInt32 i = 0; i < output->mNumberBuffers; i++) if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
            return noErr;
        }
        AUAudioUnitStatus status = noErr;
        if (frames > engine->out[0][0].size() || output->mNumberBuffers < 1 || bus < 0 || bus >= buses) status = kAudioUnitErr_TooManyFramesToProcess;
        uint32_t bit = status == noErr ? 1u << bus : 0;
        if (bit && !(engine->outputsUsed.fetch_or(bit) & bit)) engine->ask();
        bool fresh = ts->mSampleTime != engine->servedTime || frames != engine->servedFrames || (engine->served & bit);
        if (status == noErr && fresh) {
            // Input first: what comes before the plug-in is other units' work, not counted in its load.
            float *in[2] = {engine->in[0].data(), engine->in[1].data()}, *side[2] = {nullptr, nullptr};
            struct Pulled { AudioBufferList list; AudioBuffer extra; };
            auto fetch = [&](NSInteger from, UInt32 channels, float *a, float *b, float *got[2]) {
                Pulled abl;
                abl.list.mNumberBuffers = channels;
                AudioBuffer *buffers = abl.list.mBuffers;
                float *room[2] = {a, b};
                for (UInt32 i = 0; i < channels; i++) { buffers[i].mNumberChannels = 1; buffers[i].mDataByteSize = (UInt32)(frames * sizeof(float)); buffers[i].mData = room[i]; }
                AudioUnitRenderActionFlags pf = 0;
                AUAudioUnitStatus r = pull ? pull(&pf, ts, frames, from, &abl.list) : kAudioUnitErr_NoConnection;
                if (r == noErr) { got[0] = (float *)buffers[0].mData; got[1] = (float *)buffers[channels > 1 ? 1 : 0].mData; }
                return r;
            };
            if (effect) {
                status = fetch(0, engine->inputChannels == 1 ? 1 : 2, in[0], in[1], in);
                float *heard[2] = {nullptr, nullptr};
                if (status == noErr && fetch(1, 2, engine->side[0].data(), engine->side[1].data(), heard) == noErr) {
                    side[0] = heard[0]; side[1] = heard[1];
                    // Left switched off until there is sound on it: some plug-ins change how they work once it is on.
                    if (!engine->sideHeard.load())
                        for (AUAudioFrameCount i = 0; i < frames; i++)
                            if (side[0][i] != 0 || side[1][i] != 0) { engine->sideHeard.store(true); engine->ask(); break; }
                }
            }
            if (status == noErr) {
                float *out[kOutputs][2];
                for (int b = 0; b < kOutputs; b++) for (int i = 0; i < 2; i++) {
                    out[b][i] = engine->out[b][i].data();
                    memset(out[b][i], 0, frames * sizeof(float));
                }
                uint64_t started = mach_absolute_time();
                host::Instance *p = engine->plugin;
                host::Msg m;
                while (p && !p->full() && engine->ring.pop(m)) p->event(m);
                for (const AURenderEvent *e = event; e && p; e = e->head.next) {
                    int64_t off = e->head.eventSampleTime - (int64_t)ts->mSampleTime;
                    int32_t o = (int32_t)(off < 0 ? 0 : off >= frames ? frames - 1 : off);
                    if (e->head.eventType == AURenderEventMIDI) {
                        p->event({true, 0, 0, {e->MIDI.data[0], e->MIDI.data[1], e->MIDI.data[2]}, o});
                    } else if (e->head.eventType == AURenderEventParameter || e->head.eventType == AURenderEventParameterRamp) {
                        host::Msg change{false, (uint32_t)e->parameter.parameterAddress, e->parameter.value, {0, 0, 0}, o};
                        p->event(change);
                        gGot++; gLastID = change.id; gLastValue = change.value;
                        if (engine->automation.push(change)) engine->ask();
                    }
                }
                if (p) engine->time(p);
                if (p && !engine->bypass.load()) {
                    p->process(effect ? in : nullptr, side[0] ? side : nullptr, out, buses, (int)frames);
                    for (int i = 0, n = engine->midiOut ? p->midiCount() : 0; i < n; i++) {
                        uint8_t bytes[3];
                        int32_t at = 0;
                        if (int length = p->midiAt(i, bytes, at)) engine->midiOut((AUEventSampleTime)ts->mSampleTime + at, 0, length, bytes);
                    }
                } else {
                    if (p) p->drop();
                    if (effect) for (int i = 0; i < 2; i++) memcpy(out[0][i], in[i], frames * sizeof(float));
                }
                uint64_t ended = mach_absolute_time();
                if (frames) {
                    float now = (float)((ended - started) * engine->secondsPerTick * engine->rate.load() / frames);
                    engine->load.store(engine->load.load() * 0.9f + now * 0.1f);
                    engine->frames.store(frames);
                    engine->rendered.store(ended);
                }
                engine->servedTime = ts->mSampleTime;
                engine->servedFrames = frames;
                engine->served = 0;
            }
        }
        if (status == noErr) {
            engine->served |= bit;
            float *left = engine->out[bus][0].data(), *right = engine->out[bus][1].data();
            if (output->mNumberBuffers == 1) {  // a mono track hears both sides
                for (AUAudioFrameCount i = 0; i < frames; i++) left[i] = 0.5f * (left[i] + right[i]);
            }
            for (UInt32 i = 0; i < output->mNumberBuffers && i < 2; i++) {
                float *made = i ? right : left;
                if (!output->mBuffers[i].mData) output->mBuffers[i].mData = made;
                else memcpy(output->mBuffers[i].mData, made, frames * sizeof(float));
                output->mBuffers[i].mDataByteSize = frames * sizeof(float);
            }
        }
        engine->busy.store(false, std::memory_order_release);
        return status;
    };
}

- (NSDictionary<NSString *, id> *)fullState {
    NSMutableDictionary *d = [([super fullState] ?: @{}) mutableCopy];
    NSDictionary *pending;
    @synchronized (self) { pending = _pending ?: _kept; }
    if (pending) {  // saving before the restore has run must not lose the saved settings
        for (NSString *key in @[@"vst3.name", @"vst3.component", @"vst3.controller"])
            if (pending[key]) d[key] = pending[key];
    } else if (_engine.plugin && _path) {
        auto c = _engine.plugin->componentState(), k = _engine.plugin->controllerState();
        d[@"vst3.name"] = _path.lastPathComponent;
        d[@"vst3.component"] = [NSData dataWithBytes:c.data() length:c.size()];
        d[@"vst3.controller"] = [NSData dataWithBytes:k.data() length:k.size()];
    }
    return d;
}
- (void)setFullState:(NSDictionary<NSString *, id> *)state {
    Mark([NSString stringWithFormat:@"restore: requested for %@", state[@"vst3.name"] ?: @"no plug-in"]);
    if (!state[@"vst3.name"]) { [super setFullState:state]; return; }
    @synchronized (self) { _pending = state; }
    _engine.restoring.store(true);
    Mark(@"restore: queued");
    // Return to the host at once: waiting here for the main thread can freeze both.
    dispatch_async(dispatch_get_main_queue(), ^{
        Mark(@"restore: main thread reached");
        NSDictionary *latest;
        @synchronized (self) { latest = self->_pending; self->_pending = nil; }
        if (latest) [self restorePlugin:latest];
        self->_engine.restoring.store(false);
    });
}
- (void)restorePlugin:(NSDictionary<NSString *, id> *)state {
    Mark(@"restore: on main thread");
    NSString *name = state[@"vst3.name"];
    // If the extension died during the last restore, skip that step once so the track can still open.
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *loadKey = [@"crashed.load." stringByAppendingString:name ?: @""];
    NSString *settingsKey = [@"crashed.settings." stringByAppendingString:name ?: @""];
    void (^guard)(NSString *, BOOL) = ^(NSString *key, BOOL on) {
        if (on) [defaults setBool:YES forKey:key]; else [defaults removeObjectForKey:key];
        [defaults synchronize];
    };
    if ([defaults boolForKey:loadKey]) {
        guard(loadKey, NO);
        @synchronized (self) { _kept = state; }
        Mark(@"restore: skipped loading, it crashed last time");
        [_log appendString:@"Loading this plug-in crashed last time. Pick it from the menu to try again.\n"];
        return;
    }
    if (name && ![name isEqualToString:_path.lastPathComponent] && self.resolver) {
        NSString *p = self.resolver(name);
        if (p) { guard(loadKey, YES); [self loadPluginAt:p]; guard(loadKey, NO); }
        else Mark(@"restore: plug-in not found");
    }
    NSData *c = state[@"vst3.component"], *k = state[@"vst3.controller"];
    if (!_engine.plugin || ![name isEqualToString:_path.lastPathComponent]) {
        // Not in this build, or it would not load. Saving the project must not throw its settings away.
        @synchronized (self) { _kept = state; }
        _loadError = [NSString stringWithFormat:@"%@ is not loaded. Its settings are kept in this project.", name];
        Mark(_loadError);
        return;
    }
    @synchronized (self) { _kept = nil; }
    if (!c) return;
    if ([defaults boolForKey:settingsKey]) {
        guard(settingsKey, NO);
        @synchronized (self) { _kept = state; }
        Mark(@"restore: skipped settings, they crashed last time");
        [_log appendString:@"Saved settings crashed last time, so defaults are loaded. The saved ones are kept in the project.\n"];
        return;
    }
    guard(settingsKey, YES);
    const uint8_t *cb = (const uint8_t *)c.bytes, *kb = (const uint8_t *)k.bytes;
    Mark([NSString stringWithFormat:@"restore: applying settings (%lu bytes)", (unsigned long)c.length]);
    _engine.lock();
    _engine.plugin->restore(std::vector<uint8_t>(cb, cb + c.length), std::vector<uint8_t>(kb, kb + k.length));
    _engine.unlock();
    Mark(@"restore: settings applied");
    for (AUParameter *a in _tree.allParameters) a.value = _tree.implementorValueProvider(a);
    guard(settingsKey, NO);
}
@end
