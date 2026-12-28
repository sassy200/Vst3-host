// Vst3SmokeTest <binary> <bundle.vst3> <instruments|effects|auto>
// Exit codes: 0 pass, 1 load failure, 2 silent or non-finite output.
#import <Cocoa/Cocoa.h>
#include "Vst3PluginInstance.h"
#include <dlfcn.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <unistd.h>

using namespace Steinberg;
using namespace Steinberg::Vst;

static std::string utf8(const TChar *s) {
    size_t n = 0; while (n < 128 && s[n]) n++;
    NSString *str = [NSString stringWithCharacters:(const unichar *)s length:n];
    return str.UTF8String ?: "";
}

static void buses(IComponent *c, MediaType media, BusDirection dir, const char *label) {
    int32 n = c->getBusCount(media, dir);
    printf("%s buses: %d\n", label, n);
    for (int32 i = 0; i < n; i++) {
        BusInfo b{};
        if (c->getBusInfo(media, dir, i, b) == kResultOk)
            printf("  [%d] \"%s\" channels=%d %s\n", i, utf8(b.name).c_str(), b.channelCount, b.busType == kMain ? "main" : "aux");
    }
}

int main(int argc, char **argv) {
    setvbuf(stdout, nullptr, _IONBF, 0);  // keep the log if the plug-in crashes
    if (argc < 4) { fprintf(stderr, "usage: Vst3SmokeTest binary bundle kind\n"); return 1; }
    @autoreleasepool {
        [NSApplication sharedApplication];
        void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
        if (!lib) { printf("dlopen failed: %s\n", dlerror()); return 1; }
        if (!dlsym(lib, "GetPluginFactory")) { printf("missing GetPluginFactory: %s\n", dlerror()); return 1; }

        std::string log;
        const int frames = 512;
        host::Instance *p = host::Instance::load(argv[1], argv[2], 48000, frames, log);
        printf("%s", log.c_str());
        if (!p) return 1;

        bool instrument = !strcmp(argv[3], "instruments");
        IPluginFactory2 *f2 = nullptr;
        if (p->pluginFactory()->queryInterface(IPluginFactory2::iid, (void **)&f2) == kResultOk) {
            for (int32 i = 0; i < f2->countClasses(); i++) {
                PClassInfo2 ci;
                if (f2->getClassInfo2(i, &ci) != kResultOk) continue;
                printf("class \"%s\" category=\"%s\" sub=\"%s\"\n", ci.name, ci.category, ci.subCategories);
                if (!strcmp(argv[3], "auto") && strstr(ci.subCategories, "Instrument")) instrument = true;
            }
            f2->release();
        }
        printf("KIND %s\n", instrument ? "instruments" : "effects");

        IComponent *c = p->component();
        buses(c, kAudio, kInput, "audio input");
        buses(c, kAudio, kOutput, "audio output");
        buses(c, kEvent, kInput, "event input");

        if (IEditController *ctl = p->controller()) {
            printf("parameters: %d\n", ctl->getParameterCount());
            for (int32 i = 0; i < ctl->getParameterCount(); i++) {
                ParameterInfo info{};
                if (ctl->getParameterInfo(i, info) == kResultOk)
                    printf("  id=%u \"%s\"\n", info.id, utf8(info.title).c_str());
            }
        } else {
            printf("no IEditController\n");
        }

        std::vector<float> inL(frames), inR(frames), outL(frames), outR(frames);
        float *in[2] = {inL.data(), inR.data()}, *out[2] = {outL.data(), outR.data()};
        float peak = 0; bool finite = true; double phase = 0;
        for (int block = 0; block < 100; block++) {
            // Effects need a signal to process: half a second of 440 Hz, then the tail.
            for (int i = 0; i < frames; i++, phase += 2 * M_PI * 440 / 48000)
                inL[i] = inR[i] = (!instrument && block < 50) ? 0.25f * (float)sin(phase) : 0;
            std::fill(outL.begin(), outL.end(), 0.f); std::fill(outR.begin(), outR.end(), 0.f);
            if (block == 0) p->event({true, 0, 0, {0x90, 60, 100}, 0});
            if (block == 60) p->event({true, 0, 0, {0x80, 60, 0}, 0});
            p->process(instrument ? nullptr : in, out, frames);
            for (float *ch : out) for (int i = 0; i < frames; i++) {
                if (!std::isfinite(ch[i])) finite = false;
                else peak = std::max(peak, std::fabs(ch[i]));
            }
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);
        }
        printf("processed 100 blocks, peak=%g finite=%s\n", peak, finite ? "yes" : "no");
        delete p;
        printf("teardown ok\n");
        // A sample player has nothing to play until the user loads an instrument.
        bool needsSounds = strcasestr(argv[2], "sforzando") != nullptr;
        _exit(finite && (peak > 1e-6f || needsSounds) ? 0 : 2);  // skip plug-in static destructors
    }
}
