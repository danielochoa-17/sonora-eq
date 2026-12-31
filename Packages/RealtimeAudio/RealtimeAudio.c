#include "RealtimeAudio.h"

#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "64-bit atomics must be lock-free");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "32-bit atomics must be lock-free");
_Static_assert(ATOMIC_POINTER_LOCK_FREE == 2, "Atomic pointers must be lock-free");

/// 0.1 dB below full scale.
const float RACeiling = 0.98855309f;
const float RASignalThreshold = 0.0005f;

static const double kShortestWarmUpSeconds = 0.1;
/// A longer preparation, which only extreme presets need, gives way to a newer request.
static const double kLongWarmUpSeconds = 10;
/// New filters are heard when 1% of their start-up error is left: ln(100).
static const double kSettledTimeConstants = 4.6;
static const double kCrossfadeSeconds = 0.02;
/// Used instead of the crossfade above when the two programs have different levels.
static const double kLevelCrossfadeSeconds = 0.3;
/// Lowest cosine of the phase between two programs that are mixed directly. At 60 degrees, a tone
/// dips by 1.25 dB halfway.
static const double kLowestPhaseCosine = 0.5;
enum { kPhaseChecks = 64 };
static const double kFadeSeconds = 0.02;
static const double kLimiterReleaseSeconds = 0.2;
/// 18 dB above full scale. Real audio can exceed full scale a little.
static const float kHighestInput = 8;
/// Highest filter coefficient that a 24 dB band can need, rounded up.
static const double kHighestCoefficient = 16;
/// Smaller filter memory is cleared, because the smallest numbers slow some processors. It stays
/// inaudible even after 31 more boosts of 24 dB, which multiply it by about 1e37.
static const double kNegligible = 1e-60;

enum { kChannels = 2, kSlots = 3 };
/// Marks a slot index that the callback has not taken yet.
enum { kFresh = 4 };

typedef struct {
    RAProgram program;
    uint64_t number;
} Slot;

typedef struct {
    double first, second;
} FilterMemory;

/// A program and its filter memory. Used only by the callback.
typedef struct {
    RAProgram program;
    uint64_t number;
    FilterMemory memory[RA_MAXIMUM_FILTERS][kChannels];
} Voice;

typedef enum {
    PhaseStable,
    /// The next voice runs unheard until its filters settle.
    PhasePreparing,
    PhaseCrossfading,
    /// Used instead of a direct crossfade when the two programs would cancel each other.
    PhaseFadingToFlat,
    PhaseFadingFromFlat,
} Phase;

typedef struct {
    double expected;
    bool known;
} Timeline;

struct RAProcessor {
    RARoute route;
    double sampleRate;
    uint32_t fadeFrames;
    double limiterRelease;

    // A program goes from one thread to the other by exchanging slots, so neither ever waits.
    // Each thread owns one slot, and the third is in `mailbox`.
    Slot slots[kSlots];
    _Atomic uint32_t mailbox;
    uint32_t controlSlot;
    uint32_t callbackSlot;
    uint64_t lastNumber;

    // Written by the control thread, read by the callback.
    /// Whether to play, in the lowest bit, and a number that changes with every request.
    _Atomic uint64_t audibleRequest;
    const RAProcessor *_Atomic muter;
    _Atomic uint64_t muterMaximumAge;
    _Atomic uint64_t muterSignalLimit;

    // Written by the callback, read by other threads.
    _Atomic uint64_t callbacks;
    _Atomic uint64_t frames;
    _Atomic uint64_t layoutFaults;
    _Atomic uint64_t invalidSamples;
    _Atomic uint64_t limitedFrames;
    _Atomic uint64_t filterResets;
    _Atomic uint64_t inputDiscontinuities;
    _Atomic uint64_t outputDiscontinuities;
    _Atomic uint64_t overloads;
    _Atomic uint64_t totalProcessingTicks;
    _Atomic uint64_t maximumProcessingTicks;
    _Atomic uint64_t firstCallbackTicks;
    _Atomic uint64_t lastCallbackTicks;
    _Atomic uint64_t firstSignalTicks;
    _Atomic uint64_t firstOutputTicks;
    _Atomic uint64_t activeProgram;
    _Atomic uint32_t minimumFrames;
    _Atomic uint32_t maximumFrames;
    _Atomic float inputPeak;
    _Atomic float outputPeak;
    /// The last request for which a whole buffer was silent.
    _Atomic uint64_t silentRequest;
    _Atomic bool stopRequested;
    _Atomic bool muterLost;

    // Used only by the callback.
    Voice voices[2];
    uint32_t activeVoice;
    Phase phase;
    /// Length of the current phase and position in it.
    uint32_t phaseLength;
    uint32_t phaseFrames;
    uint32_t fadePosition;
    double limiterGain;
    Timeline inputTimeline;
    Timeline outputTimeline;
};

typedef struct {
    float *samples;
    uint32_t stride;
    uint32_t frames;
} ChannelView;

// MARK: - Control thread

static bool isUsable(const RAProgram *program) {
    if (!(program->preamp > 0 && program->preamp <= 1)
        || program->filterCount > RA_MAXIMUM_FILTERS) {
        return false;
    }
    for (uint32_t index = 0; index < program->filterCount; index++) {
        const RAFilter filter = program->filters[index];
        // A NaN fails every comparison.
        const bool isStable = fabs(filter.a2) < 1 && fabs(filter.a1) < 1 + filter.a2;
        const bool isBounded = fabs(filter.b0) <= kHighestCoefficient
            && fabs(filter.b1) <= kHighestCoefficient && fabs(filter.b2) <= kHighestCoefficient;
        if (!isStable || !isBounded) {
            return false;
        }
    }
    return true;
}

static uint32_t framesIn(double seconds, double sampleRate) {
    return (uint32_t)fmin(UINT32_MAX, fmax(1, round(seconds * sampleRate)));
}

static bool isStereo(RAChannel left, RAChannel right, uint32_t bufferCount) {
    return left.buffer < bufferCount && right.buffer < bufferCount
        && left.channel < left.channelCount && right.channel < right.channelCount
        && (left.buffer != right.buffer
            || (left.channel != right.channel && left.channelCount == right.channelCount));
}

RAProcessor *RAProcessorCreate(double sampleRate, RARoute route, const RAProgram *program) {
    if (!isfinite(sampleRate) || sampleRate < 1000 || sampleRate > 1e6 || !isUsable(program)
        || !isStereo(route.inputLeft, route.inputRight, route.inputBufferCount)
        || !isStereo(route.outputLeft, route.outputRight, route.outputBufferCount)) {
        return NULL;
    }
    RAProcessor *processor = calloc(1, sizeof(RAProcessor));
    if (processor == NULL) {
        return NULL;
    }
    processor->route = route;
    processor->sampleRate = sampleRate;
    processor->fadeFrames = framesIn(kFadeSeconds, sampleRate);
    processor->limiterRelease = 1 - exp(-1 / (kLimiterReleaseSeconds * sampleRate));
    processor->controlSlot = 0;
    processor->callbackSlot = 1;
    atomic_store(&processor->mailbox, 2);
    processor->lastNumber = 1;
    processor->voices[0].program = *program;
    processor->voices[0].number = 1;
    atomic_store(&processor->activeProgram, 1);
    processor->limiterGain = 1;
    return processor;
}

void RAProcessorDestroy(RAProcessor *processor) {
    free(processor);
}

uint64_t RAProcessorSetProgram(RAProcessor *processor, const RAProgram *program) {
    if (!isUsable(program)) {
        return 0;
    }
    processor->lastNumber += 1;
    Slot *slot = &processor->slots[processor->controlSlot];
    slot->program = *program;
    slot->number = processor->lastNumber;
    const uint32_t previous = atomic_exchange_explicit(
        &processor->mailbox, processor->controlSlot | kFresh, memory_order_acq_rel);
    processor->controlSlot = previous & ~(uint32_t)kFresh;
    return processor->lastNumber;
}

void RAProcessorSetAudible(RAProcessor *processor, bool audible) {
    const uint64_t request = atomic_load(&processor->audibleRequest);
    if ((request & 1) != audible) {
        atomic_store(&processor->audibleRequest, ((request | 1) + 1) | audible);
    }
}

bool RAProcessorIsSilent(const RAProcessor *processor) {
    const uint64_t request = atomic_load(&processor->audibleRequest);
    // An older callback can only confirm an older request.
    return atomic_load(&processor->stopRequested) || atomic_load(&processor->muterLost)
        || (!(request & 1) && atomic_load(&processor->silentRequest) == request);
}

static uint64_t hostTicks(double seconds) {
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    const double ticksPerSecond = 1e9 * timebase.denom / timebase.numer;
    // A NaN fails the comparison and becomes zero, which keeps the processor silent.
    return (uint64_t)((seconds > 0 ? fmin(seconds, 3600) : 0) * ticksPerSecond);
}

void RAProcessorRequireMuter(RAProcessor *processor, const RAProcessor *muter, double maximumAge,
                             double signalLimit) {
    atomic_store(&processor->muterMaximumAge, hostTicks(maximumAge));
    atomic_store(&processor->muterSignalLimit, hostTicks(signalLimit));
    atomic_store(&processor->muter, muter);
}

bool RAProcessorMuterLost(const RAProcessor *processor) {
    return atomic_load(&processor->muterLost);
}

bool RAProcessorStopRequested(const RAProcessor *processor) {
    return atomic_load(&processor->stopRequested);
}

RAStats RAProcessorReadStats(const RAProcessor *processor) {
    return (RAStats){
        .callbacks = atomic_load(&processor->callbacks),
        .frames = atomic_load(&processor->frames),
        .layoutFaults = atomic_load(&processor->layoutFaults),
        .invalidSamples = atomic_load(&processor->invalidSamples),
        .limitedFrames = atomic_load(&processor->limitedFrames),
        .filterResets = atomic_load(&processor->filterResets),
        .inputDiscontinuities = atomic_load(&processor->inputDiscontinuities),
        .outputDiscontinuities = atomic_load(&processor->outputDiscontinuities),
        .overloads = atomic_load(&processor->overloads),
        .totalProcessingTicks = atomic_load(&processor->totalProcessingTicks),
        .maximumProcessingTicks = atomic_load(&processor->maximumProcessingTicks),
        .firstCallbackTicks = atomic_load(&processor->firstCallbackTicks),
        .firstSignalTicks = atomic_load(&processor->firstSignalTicks),
        .firstOutputTicks = atomic_load(&processor->firstOutputTicks),
        .activeProgram = atomic_load(&processor->activeProgram),
        .minimumFramesPerCallback = atomic_load(&processor->minimumFrames),
        .maximumFramesPerCallback = atomic_load(&processor->maximumFrames),
    };
}

RAPeaks RAProcessorTakePeaks(RAProcessor *processor) {
    return (RAPeaks){
        .input = atomic_exchange(&processor->inputPeak, 0),
        .output = atomic_exchange(&processor->outputPeak, 0),
    };
}

// MARK: - Callback. No allocation, locks, system calls or logging below this line.

static void add(_Atomic uint64_t *counter, uint64_t amount) {
    if (amount > 0) {
        atomic_fetch_add_explicit(counter, amount, memory_order_relaxed);
    }
}

static void raisePeak(_Atomic float *peak, float value) {
    if (value > atomic_load_explicit(peak, memory_order_relaxed)) {
        atomic_store_explicit(peak, value, memory_order_relaxed);
    }
}

static void recordOnce(_Atomic uint64_t *time, uint64_t ticks) {
    // Only the callback writes, so a separate read and write cannot race.
    if (atomic_load_explicit(time, memory_order_relaxed) == 0) {
        atomic_store_explicit(time, ticks, memory_order_release);
    }
}

OSStatus RAProcessorOverloadListener(AudioObjectID device,
                                     UInt32 addressCount,
                                     const AudioObjectPropertyAddress *addresses,
                                     void *clientData) {
    (void)device;
    (void)addressCount;
    (void)addresses;
    add(&((RAProcessor *)clientData)->overloads, 1);
    return noErr;
}

static bool viewChannel(const AudioBufferList *list, RAChannel channel, ChannelView *view) {
    if (channel.buffer >= list->mNumberBuffers) {
        return false;
    }
    const AudioBuffer *buffer = &list->mBuffers[channel.buffer];
    // Core Audio passes a null pointer with a nonzero size for a disabled stream.
    if (buffer->mData == NULL || buffer->mNumberChannels != channel.channelCount
        || channel.channel >= channel.channelCount
        || buffer->mDataByteSize % (sizeof(float) * buffer->mNumberChannels) != 0) {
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

bool RAIsWithin(uint64_t start, uint64_t now, uint64_t limit) {
    // The start can come from another thread, so it can be slightly later.
    const uint64_t elapsed = now > start ? now - start : 0;
    return start != 0 && limit > 0 && elapsed <= limit;
}

/// Returns whether captured audio may play.
static bool originalIsMuted(const RAProcessor *processor) {
    const RAProcessor *muter = atomic_load_explicit(&processor->muter, memory_order_acquire);
    if (muter == NULL) {
        return true;
    }
    if (atomic_load_explicit(&processor->muterLost, memory_order_relaxed)) {
        return false;
    }
    const uint64_t maximumAge
        = atomic_load_explicit(&processor->muterMaximumAge, memory_order_relaxed);
    const uint64_t signalLimit
        = atomic_load_explicit(&processor->muterSignalLimit, memory_order_relaxed);
    // Read before the times of the muter. A signal that arrives during this check is then in time.
    const uint64_t now = mach_absolute_time();
    const uint64_t last = atomic_load_explicit(&muter->lastCallbackTicks, memory_order_acquire);
    const uint64_t first = atomic_load_explicit(&muter->firstCallbackTicks, memory_order_relaxed);
    const uint64_t signal = atomic_load_explicit(&muter->firstSignalTicks, memory_order_relaxed);
    return RAIsWithin(last, now, maximumAge)
        && RAIsWithin(first, signal != 0 ? signal : now, signalLimit)
        && !atomic_load_explicit(&muter->stopRequested, memory_order_acquire);
}

/// Stops playback for good, like a layout fault. The original may be back already, so there is no
/// time to fade. The output must be silent before this call, because it confirms the silence.
static void loseMuter(RAProcessor *processor) {
    processor->fadePosition = 0;
    atomic_store_explicit(&processor->muterLost, true, memory_order_release);
}

/// Only a plausible sample raises the peak, so an invalid one cannot pass for captured signal.
static float cleanSample(float sample, float *peak, uint64_t *rejected) {
    if (fabsf(sample) <= kHighestInput) {
        *peak = fmaxf(*peak, fabsf(sample));
        return sample;
    }
    *rejected += 1;
    return 0;
}

static bool isSameFilter(const RAFilter *first, const RAFilter *second) {
    return first->b0 == second->b0 && first->b1 == second->b1 && first->b2 == second->b2
        && first->a1 == second->a1 && first->a2 == second->a2;
}

static void startPhase(RAProcessor *processor, Phase phase, double seconds) {
    processor->phase = phase;
    processor->phaseFrames = 0;
    processor->phaseLength = framesIn(seconds, processor->sampleRate);
}

/// Seconds in which the slowest part of the filter's memory falls to 1/e.
static double timeConstant(const RAFilter *filter, double sampleRate) {
    const double discriminant = filter->a1 * filter->a1 - 4 * filter->a2;
    const double radius = discriminant > 0
        ? (fabs(filter->a1) + sqrt(discriminant)) / 2 : sqrt(filter->a2);
    return radius > 0 ? -1 / (log(radius) * sampleRate) : 0;
}

/// Takes the latest program, if any, and prepares the unheard voice with it.
static void takeProgram(RAProcessor *processor) {
    if (!(atomic_load_explicit(&processor->mailbox, memory_order_relaxed) & kFresh)) {
        return;
    }
    const uint32_t taken = atomic_exchange_explicit(
        &processor->mailbox, processor->callbackSlot, memory_order_acq_rel);
    processor->callbackSlot = taken & ~(uint32_t)kFresh;
    const Slot *slot = &processor->slots[processor->callbackSlot];
    const Voice *active = &processor->voices[processor->activeVoice];
    Voice *next = &processor->voices[1 - processor->activeVoice];
    next->program = slot->program;
    next->number = slot->number;
    memset(next->memory, 0, sizeof(next->memory));
    // Filters that start both programs already have the right memory.
    uint32_t index = 0;
    while (index < next->program.filterCount && index < active->program.filterCount
           && isSameFilter(&next->program.filters[index], &active->program.filters[index])) {
        memcpy(next->memory[index], active->memory[index], sizeof(next->memory[index]));
        index += 1;
    }
    // Each filter waits for the ones before it, so the times add up.
    double settling = 0;
    for (; index < next->program.filterCount; index++) {
        settling += timeConstant(&next->program.filters[index], processor->sampleRate);
    }
    startPhase(processor, PhasePreparing,
               fmax(kShortestWarmUpSeconds, settling * kSettledTimeConstants));
}

static double runFilters(Voice *voice, uint32_t channel, double sample) {
    for (uint32_t index = 0; index < voice->program.filterCount; index++) {
        const RAFilter *filter = &voice->program.filters[index];
        FilterMemory *memory = &voice->memory[index][channel];
        const double result = filter->b0 * sample + memory->first;
        memory->first = filter->b1 * sample - filter->a1 * result + memory->second;
        memory->second = filter->b2 * sample - filter->a2 * result;
        sample = result;
    }
    return sample;
}

/// Clears memory that is invalid, or so small that it only slows the processor.
static void checkMemory(RAProcessor *processor, Voice *voice) {
    for (uint32_t index = 0; index < voice->program.filterCount; index++) {
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            FilterMemory *memory = &voice->memory[index][channel];
            if (!isfinite(memory->first) || !isfinite(memory->second)) {
                memset(voice->memory, 0, sizeof(voice->memory));
                add(&processor->filterResets, 1);
                return;
            }
            if (fabs(memory->first) < kNegligible && fabs(memory->second) < kNegligible) {
                *memory = (FilterMemory){0, 0};
            }
        }
    }
}

/// Multiplies a complex response by that of a filter, without the scale of its denominator.
static void applyResponse(const RAFilter *filter, double cosine, double sine, double value[2]) {
    // z^-1 is (cosine, -sine), and z^-2 is its square.
    const double cosine2 = cosine * cosine - sine * sine;
    const double sine2 = 2 * sine * cosine;
    const double upReal = filter->b0 + filter->b1 * cosine + filter->b2 * cosine2;
    const double upImaginary = -(filter->b1 * sine + filter->b2 * sine2);
    const double downReal = 1 + filter->a1 * cosine + filter->a2 * cosine2;
    const double downImaginary = -(filter->a1 * sine + filter->a2 * sine2);
    // Multiplying by the conjugate gives the same phase as dividing.
    const double real = upReal * downReal + upImaginary * downImaginary;
    const double imaginary = upImaginary * downReal - upReal * downImaginary;
    const double product[2] = {
        value[0] * real - value[1] * imaginary, value[0] * imaginary + value[1] * real,
    };
    // Only the phase matters, and without this the size could overflow.
    const double size = hypot(product[0], product[1]);
    value[0] = size > 0 ? product[0] / size : value[0];
    value[1] = size > 0 ? product[1] / size : value[1];
}

/// Whether some tone would nearly disappear halfway through a direct crossfade.
static bool wouldCancel(const RAProgram *first, const RAProgram *second) {
    for (uint32_t check = 0; check < kPhaseChecks; check++) {
        // Spread evenly in pitch over about 11 octaves, up to near half the sample rate.
        const double angle = 3.1 * pow(2, -11.0 * check / kPhaseChecks);
        const double cosine = cos(angle), sine = sin(angle);
        double responses[2][2] = {{1, 0}, {1, 0}};
        for (uint32_t index = 0; index < first->filterCount; index++) {
            applyResponse(&first->filters[index], cosine, sine, responses[0]);
        }
        for (uint32_t index = 0; index < second->filterCount; index++) {
            applyResponse(&second->filters[index], cosine, sine, responses[1]);
        }
        if (responses[0][0] * responses[1][0] + responses[0][1] * responses[1][1]
            < kLowestPhaseCosine) {
            return true;
        }
    }
    return false;
}

/// Moves to the next phase when the current one is complete.
static void advancePhase(RAProcessor *processor) {
    if (processor->phase == PhaseStable) {
        return;
    }
    processor->phaseFrames += 1;
    if (processor->phaseFrames < processor->phaseLength) {
        return;
    }
    const Voice *next = &processor->voices[1 - processor->activeVoice];
    if (processor->phase == PhasePreparing) {
        const Voice *active = &processor->voices[processor->activeVoice];
        startPhase(processor,
                   wouldCancel(&active->program, &next->program)
                       ? PhaseFadingToFlat : PhaseCrossfading,
                   next->program.preamp == active->program.preamp
                       ? kCrossfadeSeconds : kLevelCrossfadeSeconds);
        return;
    }
    if (processor->phase == PhaseFadingToFlat) {
        processor->phase = PhaseFadingFromFlat;
        processor->phaseFrames = 0;
        return;
    }
    processor->activeVoice = 1 - processor->activeVoice;
    processor->phase = PhaseStable;
    atomic_store_explicit(&processor->activeProgram, next->number, memory_order_release);
}

static double advanceFade(RAProcessor *processor, bool audible) {
    if (audible && processor->fadePosition < processor->fadeFrames) {
        processor->fadePosition += 1;
    } else if (!audible && processor->fadePosition > 0) {
        processor->fadePosition -= 1;
    }
    return (double)processor->fadePosition / processor->fadeFrames;
}

/// Lowers both channels together, at once, and returns to full level slowly.
static bool limitFrame(RAProcessor *processor, double frame[kChannels]) {
    const double peak = fmax(fabs(frame[0]), fabs(frame[1]));
    const double allowed = peak > RACeiling ? RACeiling / peak : 1;
    double gain = processor->limiterGain;
    gain += (1 - gain) * processor->limiterRelease;
    if (gain > 1 - 1e-6) {
        gain = 1;
    }
    gain = fmin(gain, allowed);
    processor->limiterGain = gain;
    frame[0] *= gain;
    frame[1] *= gain;
    return gain < 1;
}

static float outputSample(double sample) {
    // Rounding to float can pass the ceiling by one step. A NaN becomes silence.
    if (!isfinite(sample)) {
        return 0;
    }
    return fmaxf(-RACeiling, fminf(RACeiling, (float)sample));
}

static void render(RAProcessor *processor, uint64_t start, const ChannelView input[kChannels],
                   const ChannelView output[kChannels], AudioBufferList *outputList) {
    const uint64_t request
        = atomic_load_explicit(&processor->audibleRequest, memory_order_acquire);
    bool plays = request & 1;
    if ((plays || processor->fadePosition > 0) && !originalIsMuted(processor)) {
        loseMuter(processor);
        plays = false;
    }
    const bool isSilent = !plays && processor->fadePosition == 0;
    if (processor->phase == PhaseStable
        || (processor->phase == PhasePreparing
            && processor->phaseLength > framesIn(kLongWarmUpSeconds, processor->sampleRate))) {
        takeProgram(processor);
    }
    uint64_t rejected = 0;
    uint64_t limited = 0;
    float inputPeak = 0;
    float outputPeak = 0;

    for (uint32_t frame = 0; frame < output[0].frames; frame++) {
        Voice *active = &processor->voices[processor->activeVoice];
        Voice *next = &processor->voices[1 - processor->activeVoice];
        const Phase phase = processor->phase;
        const double progress = (processor->phaseFrames + 1.0) / processor->phaseLength;
        const double flatLevel = fmin(active->program.preamp, next->program.preamp);
        const double fade = advanceFade(processor, plays);
        double mixed[kChannels];
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            const float sample = cleanSample(
                input[channel].samples[frame * input[channel].stride], &inputPeak, &rejected);
            double result = runFilters(active, channel, sample) * active->program.preamp;
            if (phase != PhaseStable) {
                const double upcoming = runFilters(next, channel, sample) * next->program.preamp;
                // Each program fits below full scale at its own level, so any mix does too.
                const double flat = sample * flatLevel;
                switch (phase) {
                case PhaseStable:
                case PhasePreparing:
                    break;
                case PhaseCrossfading:
                    result += (upcoming - result) * progress;
                    break;
                case PhaseFadingToFlat:
                    result += (flat - result) * progress;
                    break;
                case PhaseFadingFromFlat:
                    result = flat + (upcoming - flat) * progress;
                    break;
                }
            }
            mixed[channel] = result * fade;
        }
        limited += limitFrame(processor, mixed);
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            const float sample = outputSample(mixed[channel]);
            output[channel].samples[frame * output[channel].stride] = sample;
            outputPeak = fmaxf(outputPeak, fabsf(sample));
        }
        advancePhase(processor);
    }

    checkMemory(processor, &processor->voices[processor->activeVoice]);
    if (processor->phase != PhaseStable) {
        checkMemory(processor, &processor->voices[1 - processor->activeVoice]);
    }
    if (!isfinite(processor->limiterGain)) {
        processor->limiterGain = 1;
    }
    if (!isSilent && !originalIsMuted(processor)) {
        // The muter failed meanwhile.
        silence(outputList);
        outputPeak = 0;
        loseMuter(processor);
    }
    raisePeak(&processor->inputPeak, inputPeak);
    raisePeak(&processor->outputPeak, outputPeak);
    if (inputPeak >= RASignalThreshold) {
        recordOnce(&processor->firstSignalTicks, start);
    }
    if (outputPeak > 0) {
        recordOnce(&processor->firstOutputTicks, mach_absolute_time());
    }
    add(&processor->invalidSamples, rejected);
    add(&processor->limitedFrames, limited);
    if (isSilent) {
        atomic_store_explicit(&processor->silentRequest, request, memory_order_release);
    }
}

static void recordFrames(RAProcessor *processor, uint32_t frames) {
    add(&processor->frames, frames);
    const uint32_t smallest
        = atomic_load_explicit(&processor->minimumFrames, memory_order_relaxed);
    if (smallest == 0 || frames < smallest) {
        atomic_store_explicit(&processor->minimumFrames, frames, memory_order_relaxed);
    }
    if (frames > atomic_load_explicit(&processor->maximumFrames, memory_order_relaxed)) {
        atomic_store_explicit(&processor->maximumFrames, frames, memory_order_relaxed);
    }
}

OSStatus RAProcessorIOProc(AudioObjectID device,
                           const AudioTimeStamp *now,
                           const AudioBufferList *input,
                           const AudioTimeStamp *inputTime,
                           AudioBufferList *output,
                           const AudioTimeStamp *outputTime,
                           void *clientData) {
    (void)device;
    (void)now;
    const uint64_t start = mach_absolute_time();
    RAProcessor *processor = clientData;
    silence(output);
    // A fault is final, so playback cannot resume before the control thread reacts.
    if (atomic_load_explicit(&processor->stopRequested, memory_order_relaxed)) {
        return noErr;
    }

    const RARoute *route = &processor->route;
    ChannelView inputs[kChannels], outputs[kChannels];
    // Empty buffers are a fault too, or they could keep a muter that captures nothing alive.
    const bool usable = input->mNumberBuffers == route->inputBufferCount
        && output->mNumberBuffers == route->outputBufferCount
        && viewChannel(input, route->inputLeft, &inputs[0])
        && viewChannel(input, route->inputRight, &inputs[1])
        && viewChannel(output, route->outputLeft, &outputs[0])
        && viewChannel(output, route->outputRight, &outputs[1])
        && outputs[0].frames > 0
        && inputs[0].frames == outputs[0].frames
        && inputs[1].frames == outputs[0].frames
        && outputs[1].frames == outputs[0].frames;

    if (usable) {
        // Another processor may play because this one runs, so only a valid callback counts.
        // The first time tells the control thread that the last one is available.
        atomic_store_explicit(&processor->lastCallbackTicks, start, memory_order_release);
        recordOnce(&processor->firstCallbackTicks, start);
        const uint32_t frames = outputs[0].frames;
        track(&processor->inputTimeline, inputTime, frames, &processor->inputDiscontinuities);
        track(&processor->outputTimeline, outputTime, frames, &processor->outputDiscontinuities);
        render(processor, start, inputs, outputs, output);
        recordFrames(processor, frames);
    } else {
        add(&processor->layoutFaults, 1);
        atomic_store_explicit(&processor->stopRequested, true, memory_order_release);
    }

    const uint64_t elapsed = mach_absolute_time() - start;
    add(&processor->totalProcessingTicks, elapsed);
    if (elapsed > atomic_load_explicit(&processor->maximumProcessingTicks, memory_order_relaxed)) {
        atomic_store_explicit(&processor->maximumProcessingTicks, elapsed, memory_order_relaxed);
    }
    add(&processor->callbacks, 1);
    return noErr;
}
