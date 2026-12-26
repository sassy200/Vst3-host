// Hands the DAW's tempo and play position to the plug-in. Without a host that offers them, as in the
// standalone app, the plug-in is given none.
#import "HostAudioUnit.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#include "pluginterfaces/vst/ivstprocesscontext.h"

// Read by Instance::process, on the same thread and within the same render call.
namespace host { extern thread_local Steinberg::Vst::ProcessContext *transport; }

@interface SHTransport : NSObject {
@public
    AUHostMusicalContextBlock musical;
    AUHostTransportStateBlock state;
    double rate;
}
@end
@implementation SHTransport @end

static char Key;

static SHTransport *TransportFor(id unit) {
    @synchronized (unit) {
        SHTransport *t = objc_getAssociatedObject(unit, &Key);
        if (!t) {
            t = [SHTransport new];
            objc_setAssociatedObject(unit, &Key, t, OBJC_ASSOCIATION_RETAIN);
        }
        return t;
    }
}

static void Fill(SHTransport *t, const AudioTimeStamp *ts, Steinberg::Vst::ProcessContext &c) {
    using Steinberg::Vst::ProcessContext;
    c.sampleRate = t->rate;
    c.projectTimeSamples = c.continousTimeSamples = (Steinberg::int64)ts->mSampleTime;
    c.state = ProcessContext::kContTimeValid;
    if (t->musical) {
        double tempo = 0, beat = 0, bar = 0, numerator = 0;
        NSInteger denominator = 0, toNextBeat = 0;
        if (t->musical(&tempo, &numerator, &denominator, &beat, &toNextBeat, &bar)) {
            if (tempo > 0) { c.tempo = tempo; c.state |= ProcessContext::kTempoValid; }
            if (numerator > 0 && denominator > 0) {
                c.timeSigNumerator = (Steinberg::int32)numerator;
                c.timeSigDenominator = (Steinberg::int32)denominator;
                c.state |= ProcessContext::kTimeSigValid;
            }
            c.projectTimeMusic = beat;
            c.barPositionMusic = bar;
            c.state |= ProcessContext::kProjectTimeMusicValid | ProcessContext::kBarPositionValid;
        }
    }
    if (t->state) {
        AUHostTransportStateFlags flags = 0;
        double position = 0, start = 0, end = 0;
        if (t->state(&flags, &position, &start, &end)) {
            c.projectTimeSamples = (Steinberg::int64)position;
            if (flags & AUHostTransportStateMoving) c.state |= ProcessContext::kPlaying;
            if (flags & AUHostTransportStateRecording) c.state |= ProcessContext::kRecording;
            if (flags & AUHostTransportStateCycling) c.state |= ProcessContext::kCycleActive;
            if (end > start) {
                c.cycleStartMusic = start;
                c.cycleEndMusic = end;
                c.state |= ProcessContext::kCycleValid;
            }
        }
    }
}

// Added from outside so the audio unit itself is left as it was.
@implementation HostAudioUnit (Transport)
+ (void)load {
    method_exchangeImplementations(class_getInstanceMethod(self, @selector(internalRenderBlock)),
                                   class_getInstanceMethod(self, @selector(sh_internalRenderBlock)));
    method_exchangeImplementations(class_getInstanceMethod(self, @selector(allocateRenderResourcesAndReturnError:)),
                                   class_getInstanceMethod(self, @selector(sh_allocateRenderResourcesAndReturnError:)));
}
// The host sets its blocks before this call, and audio is not running yet.
- (BOOL)sh_allocateRenderResourcesAndReturnError:(NSError **)error {
    if (![self sh_allocateRenderResourcesAndReturnError:error]) return NO;  // the original, after the exchange
    SHTransport *t = TransportFor(self);
    t->musical = self.musicalContextBlock;
    t->state = self.transportStateBlock;
    t->rate = self.outputBusses[0].format.sampleRate;
    return YES;
}
- (AUInternalRenderBlock)sh_internalRenderBlock {
    AUInternalRenderBlock render = [self sh_internalRenderBlock];  // the original
    SHTransport *t = TransportFor(self);
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, AUAudioFrameCount frames, NSInteger bus,
                              AudioBufferList *output, const AURenderEvent *event, AURenderPullInputBlock pull) {
        Steinberg::Vst::ProcessContext context = {};
        bool offered = t->musical || t->state;
        if (offered) Fill(t, ts, context);
        host::transport = offered ? &context : nullptr;
        AUAudioUnitStatus status = render(flags, ts, frames, bus, output, event, pull);
        host::transport = nullptr;
        return status;
    };
}
@end
