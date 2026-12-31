#include "RealtimeAudio.h"

#include <float.h>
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

/// Smooth, but still quick enough to compare presets.
static const double kShortestChangeSeconds = 0.3;
/// A change cannot be interrupted, so even extreme presets get no more time than this.
static const double kLongestChangeSeconds = 2;
/// How far the filters together may lag behind a change at any center, in decibels.
static const double kLargestLag = 1;
/// A filter that leaves is removed when its memory is this small, 100 dB below full scale.
static const double kInaudible = 1e-5;
/// Fades what a removed filter still holds. A very narrow one would otherwise ring for minutes.
static const double kRemovalFadeSeconds = 0.1;
/// Shortest distance, in radians per sample, from a center to 0 and to half the sample rate. Closer
/// centers leave too few digits in the coefficients.
static const double kEdgeMargin = 1e-4;
static const double kHighestGain = 24;
static const double kLowestSampleRate = 1000, kHighestSampleRate = 1e6;
static const double kLowestQ = 0.01, kHighestQ = 100;
static const double kFadeSeconds = 0.02;
static const double kLimiterReleaseSeconds = 0.2;
/// 18 dB above full scale. Real audio can exceed full scale a little.
static const float kHighestInput = 8;
/// Smaller filter memory is cleared, because the smallest numbers slow some processors. It stays
/// inaudible even after 31 more boosts of 24 dB, which multiply it by about 1e37.
static const double kNegligible = 1e-60;

enum { kChannels = 2, kSlots = 3 };
/// A change can remove every filter of one program and add every filter of another.
enum { kMaximumStages = 2 * RA_MAXIMUM_BANDS };
/// Marks a slot index that the callback has not taken yet.
enum { kFresh = 4 };

typedef struct {
    RAProgram program;
    uint64_t number;
} Slot;

typedef struct {
    double first, second;
} FilterMemory;

/// The peaking filter of the W3C Audio EQ Cookbook.
///
/// A change moves its gain in even steps of decibels. A band that appears starts at 0 dB, where the
/// filter returns its input exactly, and one that leaves ends there. So nothing has to be mixed,
/// and no tone can be cancelled on the way.
typedef struct {
    RABand band;
    double cosine, alpha;
    /// The cookbook's A, the square root of the linear gain, and its inverse.
    double root, inverseRoot;
    /// What a frame of the change multiplies them by.
    double rootFactor, inverseRootFactor;
    /// Gain after the change, in decibels.
    double nextGain;
    double b0, b1, b2, a1, a2;
    FilterMemory memory[kChannels];
    bool isLeaving;
    /// Its gain reached 0 dB, so it only holds a remainder of earlier sound.
    bool hasLeft;
    /// Turns its memory into the highest sample that the remainder can still reach.
    double remainderScale;
} Stage;

typedef struct {
    Stage stages[kMaximumStages];
    uint32_t count;
} Chain;

typedef enum {
    PhaseStable,
    PhaseChanging,
    /// Bands at 0 dB still hold a remainder of earlier sound, which fades.
    PhaseRemoving,
} Phase;

typedef struct {
    double expected;
    bool known;
} Timeline;

struct RAProcessor {
    RARoute route;
    double sampleRate;
    uint32_t fadeFrames;
    /// What a frame multiplies the memory of leaving bands by.
    double removalFade;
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
    Chain chains[2];
    uint32_t activeChain;
    double level, nextLevel, levelFactor;
    uint64_t nextNumber;
    Phase phase;
    /// Length of the current phase and position in it.
    uint32_t phaseLength;
    uint32_t phaseFrames;
    uint32_t fadePosition;
    double limiterGain;
    Timeline inputTimeline;
    Timeline outputTimeline;

    /// One for each output buffer of the route.
    uint32_t outputChannelCounts[];
};

typedef struct {
    float *samples;
    uint32_t stride;
    uint32_t frames;
} ChannelView;

// MARK: - Control thread

static double angleOf(const RABand *band, double sampleRate) {
    return 2 * M_PI * band->frequency / sampleRate;
}

static bool isUsable(const RAProgram *program, double sampleRate) {
    if (!(program->preamp > 0 && program->preamp <= 1)
        || program->bandCount > RA_MAXIMUM_BANDS) {
        return false;
    }
    for (uint32_t index = 0; index < program->bandCount; index++) {
        const RABand *band = &program->bands[index];
        const double angle = angleOf(band, sampleRate);
        // A NaN fails every comparison.
        if (!(angle >= kEdgeMargin && M_PI - angle >= kEdgeMargin
              && fabs(band->gain) <= kHighestGain
              && band->q >= kLowestQ && band->q <= kHighestQ)) {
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

static void updateCoefficients(Stage *stage) {
    const double narrow = stage->alpha * stage->inverseRoot;
    const double wide = stage->alpha * stage->root;
    const double scale = 1 / (1 + narrow);
    stage->b0 = (1 + wide) * scale;
    stage->b1 = -2 * stage->cosine * scale;
    stage->b2 = (1 - wide) * scale;
    stage->a1 = stage->b1;
    stage->a2 = (1 - narrow) * scale;
}

static void setGain(Stage *stage, double gain) {
    stage->band.gain = gain;
    stage->root = pow(10, gain / 40);
    stage->inverseRoot = 1 / stage->root;
    updateCoefficients(stage);
}

static void initializeStage(Stage *stage, const RABand *band, double gain, double sampleRate) {
    memset(stage, 0, sizeof(*stage));
    const double angle = angleOf(band, sampleRate);
    stage->band = *band;
    stage->cosine = cos(angle);
    stage->nextGain = band->gain;
    stage->alpha = sin(angle) / (2 * band->q);
    setGain(stage, gain);
}

RAProcessor *RAProcessorCreate(double sampleRate, RARoute route,
                               const uint32_t *outputChannelCounts, const RAProgram *program) {
    if (!(sampleRate >= kLowestSampleRate && sampleRate <= kHighestSampleRate)
        || !isUsable(program, sampleRate)
        || !isStereo(route.inputLeft, route.inputRight, route.inputBufferCount)
        || !isStereo(route.outputLeft, route.outputRight, route.outputBufferCount)) {
        return NULL;
    }
    const size_t countsSize = route.outputBufferCount * sizeof(uint32_t);
    RAProcessor *processor = calloc(1, sizeof(RAProcessor) + countsSize);
    if (processor == NULL) {
        return NULL;
    }
    processor->route = route;
    memcpy(processor->outputChannelCounts, outputChannelCounts, countsSize);
    processor->sampleRate = sampleRate;
    processor->fadeFrames = framesIn(kFadeSeconds, sampleRate);
    processor->removalFade = exp(-1 / (kRemovalFadeSeconds * sampleRate));
    processor->limiterRelease = 1 - exp(-1 / (kLimiterReleaseSeconds * sampleRate));
    processor->controlSlot = 0;
    processor->callbackSlot = 1;
    atomic_store(&processor->mailbox, 2);
    processor->lastNumber = 1;
    processor->level = program->preamp;
    processor->chains[0].count = program->bandCount;
    for (uint32_t index = 0; index < program->bandCount; index++) {
        const RABand *band = &program->bands[index];
        initializeStage(&processor->chains[0].stages[index], band, band->gain, sampleRate);
    }
    atomic_store(&processor->activeProgram, 1);
    processor->limiterGain = 1;
    return processor;
}

void RAProcessorDestroy(RAProcessor *processor) {
    free(processor);
}

uint64_t RAProcessorSetProgram(RAProcessor *processor, const RAProgram *program) {
    if (!isUsable(program, processor->sampleRate)) {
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
        || buffer->mDataByteSize == 0
        || buffer->mDataByteSize % (sizeof(float) * buffer->mNumberChannels) != 0) {
        return false;
    }
    view->samples = (float *)buffer->mData + channel.channel;
    view->stride = buffer->mNumberChannels;
    view->frames = (uint32_t)(buffer->mDataByteSize / (sizeof(float) * buffer->mNumberChannels));
    return true;
}

static bool hasApprovedOutput(const RAProcessor *processor, const AudioBufferList *output) {
    if (output->mNumberBuffers != processor->route.outputBufferCount) {
        return false;
    }
    for (uint32_t index = 0; index < output->mNumberBuffers; index++) {
        if (output->mBuffers[index].mNumberChannels != processor->outputChannelCounts[index]) {
            return false;
        }
    }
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
    // Without this check, the extra time below would turn a limit of 0 into a valid one.
    return signalLimit > 0 && RAIsWithin(last, now, maximumAge)
        // A callback that started in time can still be measuring its signal, so it gets the time
        // that any callback may take.
        && RAIsWithin(first, signal != 0 ? signal : now,
                      signal != 0 ? signalLimit : signalLimit + maximumAge)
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

static void startPhase(RAProcessor *processor, Phase phase, uint32_t frames) {
    processor->phase = phase;
    processor->phaseFrames = 0;
    processor->phaseLength = frames;
}

/// Seconds in which the slowest sound that a stage holds or removes falls to 1/e. A narrow cut
/// settles as fast as a wide filter, but the sound that it removes returns as slowly as the
/// opposite boost settles.
static double timeConstant(const Stage *stage, double sampleRate) {
    const double gain = fmax(fabs(stage->band.gain), fabs(stage->nextGain));
    return pow(10, gain / 40) / (stage->alpha * sampleRate);
}

/// Decibels that a filter adds at a frequency. Warping near half the sample rate does not matter
/// for the length of a change.
static double responseAt(double frequency, const Stage *stage, double gain) {
    const double ratio = frequency / stage->band.frequency;
    const double distance = stage->band.q * (ratio - 1 / ratio);
    const double power = pow(10, gain / 20);
    return 10 * log10((distance * distance + power) / (distance * distance + 1 / power));
}

/// Seconds that a change needs. A filter lags behind by the decibels that it and the stages before
/// it move in one time constant, and the lags of overlapping stages add up.
static double changeSeconds(const Chain *chain, double sampleRate) {
    double seconds = kShortestChangeSeconds;
    for (uint32_t center = 0; center < chain->count; center++) {
        const double frequency = chain->stages[center].band.frequency;
        double moved = 0, lag = 0;
        for (uint32_t index = 0; index < chain->count; index++) {
            const Stage *stage = &chain->stages[index];
            const double before = responseAt(frequency, stage, stage->band.gain);
            const double after = responseAt(frequency, stage, stage->nextGain);
            const double highest = fmax(fabs(stage->band.gain), fabs(stage->nextGain));
            // How much of the stage reaches this frequency, from 0 to 1.
            const double share
                = highest > 0 ? fmax(fabs(before), fabs(after)) / highest : 0;
            moved += fabs(after - before);
            lag += share * moved * timeConstant(stage, sampleRate);
        }
        seconds = fmax(seconds, lag / kLargestLag);
    }
    return fmin(kLongestChangeSeconds, seconds);
}

/// The first band from `index` on with the same frequency and Q, or the count if there is none.
static uint32_t findBand(const RAProgram *program, uint32_t index, const RABand *band) {
    while (index < program->bandCount
           && (program->bands[index].frequency != band->frequency
               || program->bands[index].q != band->q)) {
        index += 1;
    }
    return index;
}

/// Builds the chain for a change. Bands with the same frequency and Q continue with a new gain. The
/// current ones keep their order and memory, because moving one would change its input.
static void mergeChains(const Chain *active, const RAProgram *program, double sampleRate,
                        Chain *merged) {
    merged->count = 0;
    uint32_t index = 0;
    for (uint32_t old = 0; old < active->count; old++) {
        const Stage *source = &active->stages[old];
        // A band that already left only fades. Bringing it back could displace one that stays.
        const uint32_t match = source->hasLeft
            ? program->bandCount : findBand(program, index, &source->band);
        const bool stays = match < program->bandCount;
        for (; stays && index < match; index++) {
            initializeStage(&merged->stages[merged->count], &program->bands[index], 0, sampleRate);
            merged->count += 1;
        }
        Stage *stage = &merged->stages[merged->count];
        merged->count += 1;
        *stage = *source;
        stage->isLeaving = !stays;
        stage->nextGain = stays ? program->bands[match].gain : 0;
        index += stays;
    }
    for (; index < program->bandCount; index++) {
        initializeStage(&merged->stages[merged->count], &program->bands[index], 0, sampleRate);
        merged->count += 1;
    }
}

/// Bands that are still fading do not delay a new program if every band of it fits beside them.
static bool canTakeProgram(const RAProcessor *processor) {
    return processor->phase == PhaseStable
        || (processor->phase == PhaseRemoving
            && processor->chains[processor->activeChain].count
                <= kMaximumStages - RA_MAXIMUM_BANDS);
}

/// Takes the latest program, if any, and starts to change to it.
static void takeProgram(RAProcessor *processor) {
    if (!(atomic_load_explicit(&processor->mailbox, memory_order_relaxed) & kFresh)) {
        return;
    }
    const uint32_t taken = atomic_exchange_explicit(
        &processor->mailbox, processor->callbackSlot, memory_order_acq_rel);
    processor->callbackSlot = taken & ~(uint32_t)kFresh;
    const Slot *slot = &processor->slots[processor->callbackSlot];
    Chain *merged = &processor->chains[1 - processor->activeChain];
    mergeChains(&processor->chains[processor->activeChain], &slot->program, processor->sampleRate,
                merged);
    processor->activeChain = 1 - processor->activeChain;
    processor->nextLevel = slot->program.preamp;
    processor->nextNumber = slot->number;

    const uint32_t frames
        = framesIn(changeSeconds(merged, processor->sampleRate), processor->sampleRate);
    // Below the smallest normal number, rounding would undo every step.
    processor->level = fmax(processor->level, DBL_MIN);
    const double nextLevel = fmax(processor->nextLevel, DBL_MIN);
    // The quotient of two valid levels can overflow, but not the difference of their logarithms.
    processor->levelFactor = exp((log(nextLevel) - log(processor->level)) / frames);
    for (uint32_t index = 0; index < merged->count; index++) {
        Stage *stage = &merged->stages[index];
        stage->rootFactor = pow(10, (stage->nextGain - stage->band.gain) / 40 / frames);
        stage->inverseRootFactor = 1 / stage->rootFactor;
    }
    startPhase(processor, PhaseChanging, frames);
}

/// Moves every gain by one frame.
static void advanceChange(RAProcessor *processor) {
    Chain *chain = &processor->chains[processor->activeChain];
    processor->level *= processor->levelFactor;
    for (uint32_t index = 0; index < chain->count; index++) {
        Stage *stage = &chain->stages[index];
        if (stage->nextGain != stage->band.gain) {
            stage->root *= stage->rootFactor;
            stage->inverseRoot *= stage->inverseRootFactor;
            updateCoefficients(stage);
        }
    }
}

/// Sets the exact values, which the steps reach only with rounding errors.
static void finishChange(RAProcessor *processor) {
    Chain *chain = &processor->chains[processor->activeChain];
    processor->level = processor->nextLevel;
    for (uint32_t index = 0; index < chain->count; index++) {
        Stage *stage = &chain->stages[index];
        setGain(stage, stage->nextGain);
        stage->hasLeft = stage->isLeaving;
        // The inverse of the sine of the resonance, also valid for a wide filter without one.
        stage->remainderScale
            = 2 / sqrt((1 + stage->a2 - stage->a1) * (1 + stage->a2 + stage->a1));
    }
    atomic_store_explicit(&processor->activeProgram, processor->nextNumber, memory_order_release);
    processor->phase = PhaseRemoving;
}

/// The highest sample that a filter can still give without input. A low sound near a zero crossing
/// leaves little in the memory, although it goes on.
static double remainderPeak(const Stage *stage, const FilterMemory *memory) {
    return fabs(memory->first)
        + fabs(memory->second - stage->a1 * memory->first / 2) * stage->remainderScale;
}

/// Fades the memory of the bands that left. At 0 dB it no longer depends on the input.
///
/// - Returns: Whether all of it is inaudible.
static bool fadeRemainders(RAProcessor *processor) {
    Chain *chain = &processor->chains[processor->activeChain];
    bool isInaudible = true;
    for (uint32_t index = 0; index < chain->count; index++) {
        Stage *stage = &chain->stages[index];
        if (!stage->hasLeft) {
            continue;
        }
        double peak = 0;
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            FilterMemory *memory = &stage->memory[channel];
            memory->first *= processor->removalFade;
            memory->second *= processor->removalFade;
            peak = fmax(peak, remainderPeak(stage, memory));
        }
        if (peak <= kInaudible) {
            // At once, because a new change can delay the removal of the band.
            memset(stage->memory, 0, sizeof(stage->memory));
        } else {
            isInaudible = false;
        }
    }
    return isInaudible;
}

static void removeLeavingStages(RAProcessor *processor) {
    Chain *chain = &processor->chains[processor->activeChain];
    uint32_t kept = 0;
    for (uint32_t index = 0; index < chain->count; index++) {
        if (!chain->stages[index].isLeaving) {
            if (kept != index) {
                chain->stages[kept] = chain->stages[index];
            }
            kept += 1;
        }
    }
    chain->count = kept;
    processor->phase = PhaseStable;
}

static double runChain(Chain *chain, uint32_t channel, double sample) {
    for (uint32_t index = 0; index < chain->count; index++) {
        Stage *stage = &chain->stages[index];
        FilterMemory *memory = &stage->memory[channel];
        const double result = stage->b0 * sample + memory->first;
        memory->first = stage->b1 * sample - stage->a1 * result + memory->second;
        memory->second = stage->b2 * sample - stage->a2 * result;
        sample = result;
    }
    return sample;
}

/// Clears memory that is invalid, or so small that it only slows the processor.
static void checkMemory(RAProcessor *processor) {
    Chain *chain = &processor->chains[processor->activeChain];
    bool isInvalid = false;
    for (uint32_t index = 0; index < chain->count; index++) {
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            FilterMemory *memory = &chain->stages[index].memory[channel];
            isInvalid |= !isfinite(memory->first) || !isfinite(memory->second);
            if (fabs(memory->first) < kNegligible && fabs(memory->second) < kNegligible) {
                *memory = (FilterMemory){0, 0};
            }
        }
    }
    if (!isInvalid) {
        return;
    }
    for (uint32_t index = 0; index < chain->count; index++) {
        memset(chain->stages[index].memory, 0, sizeof(chain->stages[index].memory));
    }
    add(&processor->filterResets, 1);
}

/// Moves the change by one frame, if there is one.
static void advancePhase(RAProcessor *processor) {
    if (processor->phase == PhaseStable) {
        return;
    }
    const bool isInaudible = fadeRemainders(processor);
    if (processor->phase == PhaseRemoving) {
        if (isInaudible) {
            removeLeavingStages(processor);
        }
        return;
    }
    processor->phaseFrames += 1;
    if (processor->phaseFrames >= processor->phaseLength) {
        finishChange(processor);
    } else {
        advanceChange(processor);
    }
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
    if (canTakeProgram(processor)) {
        takeProgram(processor);
    }
    uint64_t rejected = 0;
    uint64_t limited = 0;
    float inputPeak = 0;
    float outputPeak = 0;

    for (uint32_t frame = 0; frame < output[0].frames; frame++) {
        Chain *chain = &processor->chains[processor->activeChain];
        const double gain = processor->level * advanceFade(processor, plays);
        double mixed[kChannels];
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            const float sample = cleanSample(
                input[channel].samples[frame * input[channel].stride], &inputPeak, &rejected);
            mixed[channel] = runChain(chain, channel, sample) * gain;
        }
        limited += limitFrame(processor, mixed);
        for (uint32_t channel = 0; channel < kChannels; channel++) {
            const float sample = outputSample(mixed[channel]);
            output[channel].samples[frame * output[channel].stride] = sample;
            outputPeak = fmaxf(outputPeak, fabsf(sample));
        }
        advancePhase(processor);
    }

    checkMemory(processor);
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
        && hasApprovedOutput(processor, output)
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
