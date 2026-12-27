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
| Dates | 2026-12-26 and 2026-12-27 |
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
| E5 Permission denied | `e7c623f` | The run started without an error. All 50 readings were 0, and it reported "no sound was captured" | Music was silent during the run and then returned | Failure is visible, but playback is muted |
| E5 Bare executable | `e7c623f` | Same as above, with 49 readings | No permission prompt was seen | No capture |
| E6 Ten minutes | `2cfd0b0` | See below | Nothing unusual in the part that was heard. Not listened to in full | Measurements passed |
| E7 Sample rate | `d1d0ff5` | Wired headphones changed from 48 to 44.1 kHz. The run stopped and named the change | Music returned | Passed |
| E7 Default output | `d1d0ff5` | Changed from headphones to speakers. The run stopped and named the change | Music returned | Passed |
| E7 Disconnection | `d1d0ff5` | Headphones unplugged. The run stopped because the device could no longer be read | Music returned | Passed |
| E8 Wired headphones | `0b181bc` | Self-capture check passed. Output to input ratio 1.0, 0.1, 0 and 1.0. No discontinuities in 32.9 s | "It sounded good" | Passed |
| E8 Bluetooth, HDMI, USB | | | | Not run |
| E9 Sleep and wake | `0b181bc` | Callbacks stopped during 61 s of sleep and resumed after waking. Signal was captured again | The owner had to resume the player | Passed for short sleep, see note |
| E10 eqMac open, silent | `567f430` | Signal captured in all 50 readings, output 0, settings unchanged | Not reported yet | Measurements passed |
| E10 eqMac open, playback | `567f430` | Self-capture check passed. Output to input ratio 0.1, 0 and 0.1. No discontinuities in 26.2 s | Not reported yet | Measurements passed |

Notes:

- **E1:** a first attempt stopped before audio started. The sub-tap object of a private
  aggregate device could not be read (`kAudioHardwareBadObjectError`). The experiment now reads
  drift compensation from the device composition. That shows the setting was accepted, not that
  compensation works.
- **E2 interruption:** the first run stopped correctly but then failed while reading its own
  aggregate device, which was still disappearing. Commit `2cfd0b0` fixes this.
- **E2 forced kill:** nothing outside the killed process can confirm that its private tap and
  aggregate device were destroyed. The evidence is that playback returned and a new run worked.
- **E7:** all three runs were silent. Sonora stops when the device changes. It does not follow
  the new device or restart, which the product will need. A first sample-rate attempt was
  abandoned and showed that closing the terminal left the experiment running without its
  launcher. Commit `d1d0ff5` fixes this, checked with a stand-in program.
- **E9:** the Mac was on power and macOS logged its light "DarkWake" state, not deep sleep. The
  one discontinuity and one overload match the pause. Signal was captured for about 2 s after
  the player resumed. A first attempt was inconclusive because sleep had paused the music, yet
  the experiment reported "passed": it only checks that signal arrived at some point.
- **E10:** eqMac's device was the default output, and Sonora played on the headphones directly,
  always 20 dB lower. The first silent reading peaked at 1.09, above full scale, and later ones
  stayed near 0.74. The cause is unknown. Two copies of the audio may have overlapped briefly.
- **eqMac was not recognized as virtual.** Its device reports a hardware transport, and its
  creator property names Core Audio. The experiment would have accepted it as a target. It now
  uses the plug-in that lists the device, which is `com.bitgapp.eqmac.driver`.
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

macOS asked for permission to record system audio on the first run, and the owner accepted. For
E5 the owner turned the permission off in System Settings.

**Without permission, macOS reports no error and delivers silence, but still mutes the original
audio.** A user who denies permission would lose all sound while Sonora runs. The product must
therefore detect missing permission before it mutes anything. One option is to start with a tap
that does not mute, and mute only after signal arrives. That option has not been tested, and
silence alone cannot tell a missing permission from nothing playing.

The bare executable, started from a terminal, also received silence. The reason is not known.
The likely one is that macOS assigned the request to the terminal application. For now, the
experiment must run from its app bundle.

## Not verified

- macOS 14.2, the current deployment target, or any version other than 27.2.1.
- Bluetooth, HDMI and external interfaces. Outputs with their own inputs are refused.
- Deep sleep, long sleep, and playback through Sonora while the Mac sleeps.
- Coexistence with eqMac at full level or for longer runs, and with any other equalizer.
- Protected content, calls, and sound that other applications send to a different output.
- Distribution with a Developer ID signature and notarization.
