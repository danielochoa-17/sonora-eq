#ifndef SONORA_REALTIME_CORE_H
#define SONORA_REALTIME_CORE_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

/// One audio channel inside an AudioBufferList.
typedef struct {
    uint32_t buffer;
    uint32_t channel;
    /// Expected number of channels in the buffer.
    uint32_t channelCount;
} SRChannel;

/// The approved layout. The callback stops playing if the real one differs.
typedef struct {
    uint32_t inputBufferCount;
    uint32_t outputBufferCount;
    SRChannel inputLeft;
    SRChannel inputRight;
    SRChannel outputLeft;
    SRChannel outputRight;
} SRRoute;

typedef CF_ENUM(uint32_t, SRMode) {
    SRModeSilent = 0,
    /// Plays captured audio multiplied by the gain.
    SRModePlay = 1,
    /// Plays only the marker tone. Captured audio never reaches the output.
    SRModeMarker = 2,
};

typedef struct {
    uint64_t callbacks;
    uint64_t frames;
    uint64_t layoutFaults;
    uint64_t nonFiniteSamples;
    /// Played samples limited to full scale.
    uint64_t clippedSamples;
    uint64_t inputDiscontinuities;
    uint64_t outputDiscontinuities;
    uint64_t overloads;
    uint64_t totalProcessingTicks;
    uint64_t maxProcessingTicks;
    /// Host time at the start of the first callback, or 0.
    uint64_t firstCallbackTicks;
    /// Host time at the start of the callback that first captured signal, or 0.
    uint64_t firstSignalTicks;
    /// Host time just after the first nonzero sample was written, or 0.
    uint64_t firstOutputTicks;
    uint32_t minFramesPerCallback;
    uint32_t maxFramesPerCallback;
} SRStats;

/// Peaks are linear amplitudes since the previous read.
typedef struct {
    float input;
    float output;
    /// Amplitude of the marker frequency found in the captured audio.
    float markerInInput;
} SRPeaks;

typedef struct SRCore SRCore;

/// Linear amplitude of the emitted marker tone.
extern const float SRMarkerAmplitude;
/// Lowest linear amplitude that counts as captured signal.
extern const float SRSignalThreshold;

/// Returns NULL if the sample rate is unusable or memory is unavailable. Starts silent.
SRCore *_Nullable SRCoreCreate(double sampleRate, SRRoute route);
/// Call only after the device has stopped calling the callback.
void SRCoreDestroy(SRCore *core);

/// Gain is clamped to 0...1, so the experiment can never raise the level.
void SRCoreSetMode(SRCore *core, SRMode mode, float gain);
/// Lets `core` play captured audio only while `muter` keeps running. Call before playing.
///
/// `core` stays silent from then on if the last callback of `muter` is older than `maximumAge`
/// seconds, if it captured no signal within `signalLimit` seconds of its first callback, or if it
/// had a layout fault. `muter` must live as long as `core`.
void SRCoreRequireMuter(SRCore *core, const SRCore *muter, double maximumAge, double signalLimit);
/// Whether a muter that last ran at host time `last` still counts as running at `now`.
/// `maximumAge` is in host time units. At 0, or if it never ran, it does not.
bool SRMuterIsRunning(uint64_t last, uint64_t now, uint64_t maximumAge);
/// Whether `core` went silent because its muter stopped.
bool SRCoreMuterLost(const SRCore *core);

bool SRCoreStopRequested(const SRCore *core);
SRStats SRCoreReadStats(const SRCore *core);
SRPeaks SRCoreTakePeaks(SRCore *core);

/// AudioDeviceIOProc. The client data must be the SRCore.
OSStatus SRCoreIOProc(AudioObjectID device,
                      const AudioTimeStamp *now,
                      const AudioBufferList *input,
                      const AudioTimeStamp *inputTime,
                      AudioBufferList *output,
                      const AudioTimeStamp *outputTime,
                      void *_Nullable clientData);

/// AudioObjectPropertyListenerProc that counts device overloads. The client data must be the
/// SRCore. Core Audio can call it on the I/O thread.
OSStatus SRCoreOverloadListener(AudioObjectID device,
                                UInt32 addressCount,
                                const AudioObjectPropertyAddress *addresses,
                                void *_Nullable clientData);

CF_ASSUME_NONNULL_END

#endif
