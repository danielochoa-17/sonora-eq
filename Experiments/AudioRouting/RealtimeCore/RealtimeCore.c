#include "RealtimeCore.h"

#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "64-bit atomics must be lock-free");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "32-bit atomics must be lock-free");

const float SRMarkerAmplitude = 0.03f;
const float SRSignalThreshold = 0.0005f;
static const double kMarkerFrequency = 1000.0;
static const double kMarkerWindowSeconds = 0.1;

typedef struct {
    double expected;
    bool known;
} Timeline;

struct SRCore {
    SRRoute route;

    // Written by the control thread, read by the callback.
    _Atomic uint32_t mode;
    _Atomic float gain;
    const SRCore *_Atomic muter;
    _Atomic uint64_t muterMaximumAge;
    _Atomic uint64_t muterSignalLimit;

    // Written by the callback, read by the control thread.
    _Atomic uint64_t callbacks;
    _Atomic uint64_t frames;
    _Atomic uint64_t layoutFaults;
    _Atomic uint64_t nonFiniteSamples;
    _Atomic uint64_t clippedSamples;
    _Atomic uint64_t inputDiscontinuities;
    _Atomic uint64_t outputDiscontinuities;
    _Atomic uint64_t overloads;
    _Atomic uint64_t totalProcessingTicks;
    _Atomic uint64_t maxProcessingTicks;
    _Atomic uint64_t firstCallbackTicks;
    _Atomic uint64_t lastCallbackTicks;
    _Atomic uint64_t firstSignalTicks;
    _Atomic uint64_t firstOutputTicks;
    _Atomic uint32_t minFrames;
    _Atomic uint32_t maxFrames;
    _Atomic float inputPeak;
    _Atomic float outputPeak;
    _Atomic float markerPeak;
    _Atomic bool stopRequested;
    _Atomic bool muterLost;

    // Used only by the callback.
    Timeline inputTimeline;
    Timeline outputTimeline;
    double stepCos, stepSin;
    double phaseCos, phaseSin;
    double sumCos, sumSin;
    uint32_t windowFrames;
    uint32_t windowPosition;
};

typedef struct {
    float *samples;
    uint32_t stride;
    uint32_t frames;
} ChannelView;

SRCore *SRCoreCreate(double sampleRate, SRRoute route) {
    if (!isfinite(sampleRate) || sampleRate <= 2 * kMarkerFrequency || sampleRate > 1e6) {
        return NULL;
    }
    SRCore *core = calloc(1, sizeof(SRCore));
    if (core == NULL) {
        return NULL;
    }
    const double step = 2 * M_PI * kMarkerFrequency / sampleRate;
    core->route = route;
    core->stepCos = cos(step);
    core->stepSin = sin(step);
    core->phaseCos = 1;
    core->windowFrames = (uint32_t)(sampleRate * kMarkerWindowSeconds);
    return core;
}

void SRCoreDestroy(SRCore *core) {
    free(core);
}

void SRCoreSetMode(SRCore *core, SRMode mode, float gain) {
    // A NaN fails both comparisons and becomes zero.
    const float safeGain = gain >= 1 ? 1 : (gain > 0 ? gain : 0);
    atomic_store(&core->gain, safeGain);
    atomic_store(&core->mode, mode);
}

static uint64_t hostTicks(double seconds) {
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    const double ticksPerSecond = 1e9 * timebase.denom / timebase.numer;
    // A NaN fails the comparison and becomes zero, which keeps the core silent.
    return (uint64_t)((seconds > 0 ? fmin(seconds, 10) : 0) * ticksPerSecond);
}

void SRCoreRequireMuter(SRCore *core, const SRCore *muter, double maximumAge, double signalLimit) {
    atomic_store(&core->muterMaximumAge, hostTicks(maximumAge));
    atomic_store(&core->muterSignalLimit, hostTicks(signalLimit));
    atomic_store(&core->muter, muter);
}

bool SRCoreMuterLost(const SRCore *core) {
    return atomic_load(&core->muterLost);
}

bool SRCoreStopRequested(const SRCore *core) {
    return atomic_load(&core->stopRequested);
}

SRStats SRCoreReadStats(const SRCore *core) {
    return (SRStats){
        .callbacks = atomic_load(&core->callbacks),
        .frames = atomic_load(&core->frames),
        .layoutFaults = atomic_load(&core->layoutFaults),
        .nonFiniteSamples = atomic_load(&core->nonFiniteSamples),
        .clippedSamples = atomic_load(&core->clippedSamples),
        .inputDiscontinuities = atomic_load(&core->inputDiscontinuities),
        .outputDiscontinuities = atomic_load(&core->outputDiscontinuities),
        .overloads = atomic_load(&core->overloads),
        .totalProcessingTicks = atomic_load(&core->totalProcessingTicks),
        .maxProcessingTicks = atomic_load(&core->maxProcessingTicks),
        .firstCallbackTicks = atomic_load(&core->firstCallbackTicks),
        .firstSignalTicks = atomic_load(&core->firstSignalTicks),
        .firstOutputTicks = atomic_load(&core->firstOutputTicks),
        .minFramesPerCallback = atomic_load(&core->minFrames),
        .maxFramesPerCallback = atomic_load(&core->maxFrames),
    };
}

SRPeaks SRCoreTakePeaks(SRCore *core) {
    return (SRPeaks){
        .input = atomic_exchange(&core->inputPeak, 0),
        .output = atomic_exchange(&core->outputPeak, 0),
        .markerInInput = atomic_exchange(&core->markerPeak, 0),
    };
}

// MARK: - Callback. No allocation, locks, system calls or logging below this line.

static void add(_Atomic uint64_t *counter, uint64_t amount) {
    atomic_fetch_add_explicit(counter, amount, memory_order_relaxed);
}

static void raisePeak(_Atomic float *peak, float value) {
    if (value > atomic_load_explicit(peak, memory_order_relaxed)) {
        atomic_store_explicit(peak, value, memory_order_relaxed);
    }
}

static void recordOnce(_Atomic uint64_t *time, uint64_t ticks) {
    // Only the callback writes, so a separate read and write cannot race.
    if (atomic_load_explicit(time, memory_order_relaxed) == 0) {
        atomic_store_explicit(time, ticks, memory_order_relaxed);
    }
}

OSStatus SRCoreOverloadListener(AudioObjectID device,
                                UInt32 addressCount,
                                const AudioObjectPropertyAddress *addresses,
                                void *clientData) {
    (void)device;
    (void)addressCount;
    (void)addresses;
    add(&((SRCore *)clientData)->overloads, 1);
    return noErr;
}

static bool viewChannel(const AudioBufferList *list, SRChannel channel, ChannelView *view) {
    if (channel.buffer >= list->mNumberBuffers) {
        return false;
    }
    const AudioBuffer *buffer = &list->mBuffers[channel.buffer];
    // Core Audio passes a null pointer with a nonzero size for a disabled stream.
    if (buffer->mData == NULL || buffer->mNumberChannels != channel.channelCount
        || channel.channel >= channel.channelCount) {
        return false;
    }
    view->samples = (float *)buffer->mData + channel.channel;
    view->stride = buffer->mNumberChannels;
    view->frames = (uint32_t)(buffer->mDataByteSize / (sizeof(float) * buffer->mNumberChannels));
    return true;
}

static void silence(AudioBufferList *list) {
    for (uint32_t index = 0; index < list->mNumberBuffers; index++) {
        if (list->mBuffers[index].mData != NULL) {
            memset(list->mBuffers[index].mData, 0, list->mBuffers[index].mDataByteSize);
        }
    }
}

static void track(Timeline *timeline, const AudioTimeStamp *time, uint32_t frames,
                  _Atomic uint64_t *gaps) {
    if (!(time->mFlags & kAudioTimeStampSampleTimeValid)) {
        // Without a timestamp, continuity cannot be shown.
        add(gaps, 1);
        timeline->known = false;
        return;
    }
    if (timeline->known && fabs(time->mSampleTime - timeline->expected) > 0.5) {
        add(gaps, 1);
    }
    timeline->expected = time->mSampleTime + frames;
    timeline->known = true;
}

static float cleanSample(float sample, uint64_t *rejected) {
    if (isfinite(sample)) {
        return sample;
    }
    *rejected += 1;
    return 0;
}

static float limitSample(float sample, uint64_t *clipped) {
    if (fabsf(sample) <= 1) {
        return sample;
    }
    *clipped += 1;
    return copysignf(1, sample);
}

static void measureMarker(SRCore *core, float sample) {
    core->sumCos += sample * core->phaseCos;
    core->sumSin += sample * core->phaseSin;
    core->windowPosition += 1;
    if (core->windowPosition < core->windowFrames) {
        return;
    }
    const double magnitude = sqrt(core->sumCos * core->sumCos + core->sumSin * core->sumSin);
    raisePeak(&core->markerPeak, (float)(2 * magnitude / core->windowFrames));
    core->sumCos = 0;
    core->sumSin = 0;
    core->windowPosition = 0;
}

static void advancePhase(SRCore *core) {
    const double nextCos = core->phaseCos * core->stepCos - core->phaseSin * core->stepSin;
    core->phaseSin = core->phaseSin * core->stepCos + core->phaseCos * core->stepSin;
    core->phaseCos = nextCos;
}

static void normalizePhase(SRCore *core) {
    // Rounding slowly changes the length of the rotating vector.
    const double length = sqrt(core->phaseCos * core->phaseCos + core->phaseSin * core->phaseSin);
    core->phaseCos /= length;
    core->phaseSin /= length;
}

bool SRMuterIsRunning(uint64_t last, uint64_t now, uint64_t maximumAge) {
    // The muter runs on another thread, so its time can be slightly later.
    const uint64_t age = now > last ? now - last : 0;
    return last != 0 && maximumAge > 0 && age <= maximumAge;
}

/// Returns whether captured audio may play. A lost muter is final, like a layout fault.
static bool originalIsMuted(SRCore *core) {
    const SRCore *muter = atomic_load_explicit(&core->muter, memory_order_acquire);
    if (muter == NULL) {
        return true;
    }
    if (atomic_load_explicit(&core->muterLost, memory_order_relaxed)) {
        return false;
    }
    const uint64_t last = atomic_load_explicit(&muter->lastCallbackTicks, memory_order_acquire);
    const uint64_t maximumAge = atomic_load_explicit(&core->muterMaximumAge, memory_order_relaxed);
    const uint64_t signalLimit = atomic_load_explicit(&core->muterSignalLimit, memory_order_relaxed);
    const uint64_t first = atomic_load_explicit(&muter->firstCallbackTicks, memory_order_relaxed);
    const uint64_t signal = atomic_load_explicit(&muter->firstSignalTicks, memory_order_relaxed);
    const uint64_t now = mach_absolute_time();
    if (SRMuterIsRunning(last, now, maximumAge)
        && SRMuterIsRunning(first, signal != 0 ? signal : now, signalLimit)
        && !atomic_load_explicit(&muter->stopRequested, memory_order_acquire)) {
        return true;
    }
    atomic_store_explicit(&core->muterLost, true, memory_order_release);
    return false;
}

static void render(SRCore *core, uint64_t start, ChannelView inLeft, ChannelView inRight,
                   ChannelView outLeft, ChannelView outRight) {
    const SRMode mode = atomic_load_explicit(&core->mode, memory_order_acquire);
    const float gain = mode == SRModePlay && originalIsMuted(core)
        ? atomic_load_explicit(&core->gain, memory_order_relaxed) : 0;
    uint64_t rejected = 0;
    uint64_t clipped = 0;
    float inputPeak = 0;
    float outputPeak = 0;

    for (uint32_t frame = 0; frame < outLeft.frames; frame++) {
        const float left = cleanSample(inLeft.samples[frame * inLeft.stride], &rejected);
        const float right = cleanSample(inRight.samples[frame * inRight.stride], &rejected);
        inputPeak = fmaxf(inputPeak, fmaxf(fabsf(left), fabsf(right)));
        measureMarker(core, 0.5f * (left + right));

        const float marker = mode == SRModeMarker
            ? SRMarkerAmplitude * (float)core->phaseSin : 0;
        advancePhase(core);
        const float playedLeft = limitSample(left * gain + marker, &clipped);
        const float playedRight = limitSample(right * gain + marker, &clipped);
        outLeft.samples[frame * outLeft.stride] = playedLeft;
        outRight.samples[frame * outRight.stride] = playedRight;
        outputPeak = fmaxf(outputPeak, fmaxf(fabsf(playedLeft), fabsf(playedRight)));
    }
    normalizePhase(core);
    raisePeak(&core->inputPeak, inputPeak);
    raisePeak(&core->outputPeak, outputPeak);
    if (inputPeak >= SRSignalThreshold) {
        recordOnce(&core->firstSignalTicks, start);
    }
    if (outputPeak > 0) {
        recordOnce(&core->firstOutputTicks, mach_absolute_time());
    }
    if (rejected > 0) {
        add(&core->nonFiniteSamples, rejected);
    }
    if (clipped > 0) {
        add(&core->clippedSamples, clipped);
    }
}

static void recordFrames(SRCore *core, uint32_t frames) {
    add(&core->frames, frames);
    const uint32_t smallest = atomic_load_explicit(&core->minFrames, memory_order_relaxed);
    if (smallest == 0 || frames < smallest) {
        atomic_store_explicit(&core->minFrames, frames, memory_order_relaxed);
    }
    if (frames > atomic_load_explicit(&core->maxFrames, memory_order_relaxed)) {
        atomic_store_explicit(&core->maxFrames, frames, memory_order_relaxed);
    }
}

OSStatus SRCoreIOProc(AudioObjectID device,
                      const AudioTimeStamp *now,
                      const AudioBufferList *input,
                      const AudioTimeStamp *inputTime,
                      AudioBufferList *output,
                      const AudioTimeStamp *outputTime,
                      void *clientData) {
    (void)device;
    (void)now;
    const uint64_t start = mach_absolute_time();
    SRCore *core = clientData;
    recordOnce(&core->firstCallbackTicks, start);
    atomic_store_explicit(&core->lastCallbackTicks, start, memory_order_release);
    silence(output);
    // A fault is final, so playback cannot resume before the control thread reacts.
    if (atomic_load_explicit(&core->stopRequested, memory_order_relaxed)) {
        return noErr;
    }

    ChannelView inLeft, inRight, outLeft, outRight;
    const bool usable = input->mNumberBuffers == core->route.inputBufferCount
        && output->mNumberBuffers == core->route.outputBufferCount
        && viewChannel(input, core->route.inputLeft, &inLeft)
        && viewChannel(input, core->route.inputRight, &inRight)
        && viewChannel(output, core->route.outputLeft, &outLeft)
        && viewChannel(output, core->route.outputRight, &outRight)
        && inLeft.frames == outLeft.frames
        && inRight.frames == outLeft.frames
        && outRight.frames == outLeft.frames;

    if (usable) {
        track(&core->inputTimeline, inputTime, inLeft.frames, &core->inputDiscontinuities);
        track(&core->outputTimeline, outputTime, outLeft.frames, &core->outputDiscontinuities);
        render(core, start, inLeft, inRight, outLeft, outRight);
        recordFrames(core, outLeft.frames);
    } else {
        add(&core->layoutFaults, 1);
        atomic_store_explicit(&core->stopRequested, true, memory_order_release);
    }

    const uint64_t elapsed = mach_absolute_time() - start;
    add(&core->totalProcessingTicks, elapsed);
    if (elapsed > atomic_load_explicit(&core->maxProcessingTicks, memory_order_relaxed)) {
        atomic_store_explicit(&core->maxProcessingTicks, elapsed, memory_order_relaxed);
    }
    add(&core->callbacks, 1);
    return noErr;
}
