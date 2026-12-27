# M1: audio routing feasibility

**Status: in progress. There is no verdict yet.** This file records the evidence collected so
far. The architecture comparison, risks and recommendation will be added when the remaining
experiments are done.

## Question

Can Sonora capture system audio, pass it through its own callback and play it on a physical
output, without installing a driver or changing the system configuration?

## Tested setup

One private aggregate device combines a private, global process tap with the physical output.
The tap excludes Sonora and mutes the original audio while it is read. See
[the plan](plans/2026-12-26-1659-feat-audio-routing-feasibility-plan.md) for the design and
[the experiment guide](../Experiments/AudioRouting/README.md) to repeat a run.

| Item | Value |
| --- | --- |
| Date | 2026-12-26 |
| Mac | Apple M3, 8 cores |
| System | macOS 27.2.1, SDK 27.0 |
| Output | Built-in speakers, 48 kHz, stereo, 512-frame buffer |
| Other equalizers | eqMac application closed, its driver still installed |
| Signing | Local ad-hoc signature |

## Results

"Measured" comes from the experiment's counters. "Heard" is what the project owner reported.

| Case | Commit | Measured | Heard | Result |
| --- | --- | --- | --- | --- |
| E1 Silent mode | `fa53fa2` | Signal captured in all 50 readings, output 0, settings unchanged | Music went silent and returned by itself | Passed |
| E2 Interruption | `fa53fa2`, repeated on `2cfd0b0` | Process ended about 0.5 s after the request | Music returned | Passed on repeat |
| E2 Hang | `fa53fa2` | The internal deadline ended the process after 15 s | Music returned | Passed |
| E2 Forced kill | `fa53fa2` | Process gone 0.1 s after SIGKILL, and a new run then worked | Music returned | Passed |
| E3 Self-capture | `2cfd0b0` | Marker sent at 0.03, captured level 0 during it and for 1 s after | Marker was audible | Passed, see note |
| E4 Playback | `2cfd0b0` | Output to input ratio 1.0, 0.1, 0 and 1.0, as requested | "It sounded good" | Passed |
| E5 Permission denied | | | | Not run |
| E6 Ten minutes | `2cfd0b0` | See below | Not listened to in full | Measurements passed |
| E7 Device changes | | | | Not run |
| E8 Other outputs | | | | Not run |
| E9 Sleep and wake | | | | Not run |
| E10 eqMac open | | | | Not run |

Notes:

- **E1:** a first attempt stopped before audio started. The sub-tap object of a private
  aggregate device could not be read (`kAudioHardwareBadObjectError`). The experiment now reads
  drift compensation from the device composition. That shows the setting was accepted, not that
  compensation works.
- **E2 interruption:** the first run stopped correctly but then failed while reading its own
  aggregate device, which was still disappearing. Commit `2cfd0b0` fixes this.
- **E2 forced kill:** nothing outside the killed process can confirm that its private tap and
  aggregate device were destroyed. The evidence is that playback returned and a new run worked.
- **E3:** the run reported failure because the owner raised the volume during it. The
  self-capture check itself passed, and passed again in E4 and E6. An earlier attempt was
  inconclusive because the music was paused.

### E6 measurements

| Measurement | Value |
| --- | --- |
| Running time | 609.8 s |
| Callbacks | 57,160, or 93.74 per second. 48,000 / 512 gives 93.75 |
| Input and output discontinuities | 0 and 0 |
| Overloads, layout faults, clipped samples | 0, 0 and 0 |
| Time in callback | 0.048 ms on average, 0.080 ms at most, of 10.67 ms available |
| Processor use of the experiment | 0.96 % of one core |

The callback time is **not** end-to-end latency, which was not measured. Processor use does not
include work that macOS does in its own audio process.

## Permission

macOS asked for permission to record system audio, and the owner accepted. The behavior after a
denial has not been tested.

## Not verified

- macOS 14.2, the current deployment target, or any version other than 27.2.1.
- Headphones, Bluetooth, HDMI and external interfaces. Outputs with their own inputs are refused.
- Sample-rate changes, disconnection, a change of default output, and sleep.
- Coexistence with eqMac or another equalizer.
- Protected content, calls, and sound that other applications send to a different output.
- Distribution with a Developer ID signature and notarization.
