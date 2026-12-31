#ifndef SONORA_REALTIME_AUDIO_H
#define SONORA_REALTIME_AUDIO_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

#define RA_MAXIMUM_FILTERS 32

/// One audio channel inside an AudioBufferList.
typedef struct {
    uint32_t buffer;
    uint32_t channel;
    /// Expected number of channels in the buffer.
    uint32_t channelCount;
} RAChannel;

/// The approved layout. The callback goes silent for good if the real one differs.
typedef struct {
    uint32_t inputBufferCount;
    uint32_t outputBufferCount;
    RAChannel inputLeft;
    RAChannel inputRight;
    RAChannel outputLeft;
    RAChannel outputRight;
} RARoute;

/// A second-order filter normalized so that a0 is 1.
typedef struct {
    double b0, b1, b2, a1, a2;
    /// Center in hertz. It only finds the filters of two programs that belong to the same band.
    double frequency;
} RAFilter;

/// Filters in series, mostly sorted by frequency, and the level that leaves room for them.
typedef struct {
    /// Linear gain, above 0 and at most 1.
    double preamp;
    uint32_t filterCount;
    RAFilter filters[RA_MAXIMUM_FILTERS];
} RAProgram;

typedef struct {
    uint64_t callbacks;
    uint64_t frames;
    uint64_t layoutFaults;
    /// Input samples that were not finite or were beyond any plausible level.
    uint64_t invalidSamples;
    /// Frames whose level the limiter reduced.
    uint64_t limitedFrames;
    /// Times that filter memory became invalid and was cleared.
    uint64_t filterResets;
    uint64_t inputDiscontinuities;
    uint64_t outputDiscontinuities;
    uint64_t overloads;
    uint64_t totalProcessingTicks;
    uint64_t maximumProcessingTicks;
    /// Host times of the first valid callback, captured signal and nonzero output, or 0.
    uint64_t firstCallbackTicks;
    uint64_t firstSignalTicks;
    uint64_t firstOutputTicks;
    /// The last program whose change finished. The first program is 1.
    uint64_t activeProgram;
    uint32_t minimumFramesPerCallback;
    uint32_t maximumFramesPerCallback;
} RAStats;

/// Highest linear amplitudes since the previous read.
typedef struct {
    float input;
    float output;
} RAPeaks;

typedef struct RAProcessor RAProcessor;

/// Highest linear amplitude that reaches the output.
extern const float RACeiling;
/// Lowest linear amplitude that counts as captured signal.
extern const float RASignalThreshold;

/// Starts silent. One control thread may call the functions below while the callback runs.
///
/// Returns NULL if the sample rate, route or program is invalid, or memory is unavailable.
RAProcessor *_Nullable RAProcessorCreate(double sampleRate, RARoute route,
                                         const RAProgram *program);
/// Call only after the device has stopped calling the callback.
void RAProcessorDestroy(RAProcessor *processor);

/// Changes to another program without a click or a jump in level. It never waits.
///
/// The change starts when the new filters have settled: 0.1 s for most programs, and
/// several seconds for very narrow filters at low frequencies. A change that needs more than 10 s
/// is dropped if a newer one arrives.
///
/// Each band then moves from its old filter to its new one, in 20 ms, or 300 ms if the levels
/// differ, or up to 2 s if narrow, low bands must follow the change. Halfway, a tone can be a few
/// decibels quieter than at both ends. With narrow bands it can also be a little louder, and the
/// limiter contains it.
///
/// A program that has not started is replaced, so the last request wins. Returns the number that
/// `activeProgram` will reach, or 0 if the program is invalid.
uint64_t RAProcessorSetProgram(RAProcessor *processor, const RAProgram *program);

/// Fades in, or fades out to exact silence. It never waits.
void RAProcessorSetAudible(RAProcessor *processor, bool audible);
/// Whether a whole buffer was silent after the last request to stop, or a layout fault or a lost
/// muter ended playback. It stays false if the device stops calling the callback, so do not wait
/// without a limit.
bool RAProcessorIsSilent(const RAProcessor *processor);

/// Lets `processor` play only while `muter`, which mutes the original sound, keeps running.
/// Call before making it audible. `muter` must live as long as `processor`.
///
/// Playback stops at once and for good if the last valid callback of `muter` is older than
/// `maximumAge` seconds, if it captured no signal within `signalLimit` seconds of its first
/// callback, or if it had a layout fault. The missing signal is noticed up to `maximumAge` later.
void RAProcessorRequireMuter(RAProcessor *processor, const RAProcessor *muter, double maximumAge,
                             double signalLimit);
bool RAProcessorMuterLost(const RAProcessor *processor);
/// Whether `now` is at most `limit` after `start`, in host time units. False if `start` or `limit`
/// is 0.
bool RAIsWithin(uint64_t start, uint64_t now, uint64_t limit);

/// Whether a layout fault stopped playback for good.
bool RAProcessorStopRequested(const RAProcessor *processor);
RAStats RAProcessorReadStats(const RAProcessor *processor);
RAPeaks RAProcessorTakePeaks(RAProcessor *processor);

/// AudioDeviceIOProc. The client data must be the RAProcessor.
OSStatus RAProcessorIOProc(AudioObjectID device,
                           const AudioTimeStamp *now,
                           const AudioBufferList *input,
                           const AudioTimeStamp *inputTime,
                           AudioBufferList *output,
                           const AudioTimeStamp *outputTime,
                           void *_Nullable clientData);

/// AudioObjectPropertyListenerProc that counts device overloads. The client data must be the
/// RAProcessor. Core Audio can call it on the I/O thread.
OSStatus RAProcessorOverloadListener(AudioObjectID device,
                                     UInt32 addressCount,
                                     const AudioObjectPropertyAddress *addresses,
                                     void *_Nullable clientData);

CF_ASSUME_NONNULL_END

#endif
