#ifndef SONORA_REALTIME_AUDIO_H
#define SONORA_REALTIME_AUDIO_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

#define RA_MAXIMUM_BANDS 32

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

/// One peaking filter.
typedef struct {
    /// Center in hertz. It must be at least 0.0001 radians per sample from 0 and from half the
    /// sample rate.
    double frequency;
    /// In decibels, from -24 to 24.
    double gain;
    /// From 0.01 to 100.
    double q;
} RABand;

/// Filters in series and the level that leaves room for them.
typedef struct {
    /// Linear gain, above 0 and at most 1.
    double preamp;
    uint32_t bandCount;
    RABand bands[RA_MAXIMUM_BANDS];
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
/// `outputChannelCounts` holds the approved number of channels of every output buffer, also of the
/// unused ones. It is copied. `sampleRate` goes from 1000 to 1,000,000 Hz.
///
/// Returns NULL if the sample rate, route or program is invalid, or memory is unavailable.
RAProcessor *_Nullable RAProcessorCreate(double sampleRate, RARoute route,
                                         const uint32_t *outputChannelCounts,
                                         const RAProgram *program);
/// Call only after the device has stopped calling the callback.
void RAProcessorDestroy(RAProcessor *processor);

/// Changes to another program without a click or a jump in level. It never waits.
///
/// The gain of each band and the level move in even steps of decibels, over 0.3 s, or up to 2 s
/// with narrow, low bands. A band with the same frequency and Q continues with its new gain. Any
/// other one appears from 0 dB or leaves to it. In the changes measured with bands up to 12 dB,
/// every tone stayed within about 1 dB of its old and new level. Moving stronger bands can pass
/// them by about 3 dB for a moment. Changes that would need more than 2 s can pass them by more:
/// 6 dB in the most extreme case measured, a 24 dB band at 20 Hz with a Q of 20. The limiter
/// contains any excess.
///
/// A change that has started is finished before the next one.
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
