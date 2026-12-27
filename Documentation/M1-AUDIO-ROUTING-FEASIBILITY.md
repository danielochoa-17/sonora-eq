# M1: audio routing feasibility

## Summary

- **Architecture verdict: NOT VALIDATED yet.** The plan requires complete listening evidence for
  E4 and E6, and some of it is missing. No experiment has shown that the design cannot work.
- **Milestone status: ADDITIONAL EXPERIMENTS REQUIRED.**

On one Mac, Sonora captured system audio, muted the original, passed the audio through its own
callback and played it on the built-in speakers and on wired headphones. The counters show no
interruption in ten minutes, and the owner heard playback return after every kind of exit that
was tried. Nothing was installed.

Missing for a conditional verdict:

- E4: explicit confirmation of the four levels and of no second copy of the sound.
- E6: ten minutes heard in full. The owner heard only part of the run.

These conditions would still apply after that:

1. The product detects missing permission before it mutes audio. Today a denial leaves the user
   without sound.
2. The product follows or restarts after an output, sample-rate or sleep change. The experiment
   only stops, or keeps running after sleep.
3. macOS 14.2, Bluetooth, HDMI and external interfaces are tested before support is claimed.
4. Permission and routing are tested again with a real signing identity and distribution format.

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
| Outputs | Built-in speakers and wired headphones, 48 kHz, stereo, 512-frame buffer |
| Other equalizers | eqMac application closed except in E10. Its driver was always installed |
| Signing | Local ad-hoc signature |

## Results

"Measured" comes from the experiment's counters. "Heard" is what the project owner reported.

| Case | Commit | Measured | Heard | Result |
| --- | --- | --- | --- | --- |
| E1 Silent mode | `fa53fa2` | Signal captured in all 50 readings, output 0, settings unchanged | Music went silent and returned by itself | Passed |
| E2 Interruption | `f1d3a80` | Process ended 0.5 s after the request, settings unchanged | Music returned within 0.6 s of that | Passed |
| E2 Hang | `f1d3a80` | The internal deadline ended the process after 15.1 s, settings unchanged | Music returned within 0.5 s of that | Passed |
| E2 Forced kill | `f1d3a80` | Process gone 0.2 s after SIGKILL, settings unchanged, and a new run then worked | Music returned within 1.3 s of that | Passed |
| E2 Normal stop | `f1d3a80` | Run completed, settings unchanged | Music returned within 0.6 s of the process ending | Passed |
| E3 Self-capture | `2cfd0b0` | Marker sent at 0.03, captured level 0 during it and for 1 s after | Marker was audible | Passed, see note |
| E4 Playback | `2cfd0b0` | Output to input ratio 1.0, 0.1, 0 and 1.0, as requested | "It sounded good" | Listening details missing |
| E5 Permission denied | `e7c623f` | The run started without an error. All 50 readings were 0, and it reported "no sound was captured" | Music was silent during the run and then returned | Failure is visible, but playback is muted |
| E5 Bare executable | `e7c623f` | Same as above, with 49 readings | No permission prompt was seen | No capture |
| E6 Ten minutes | `2cfd0b0` | See below | Nothing unusual in the part that was heard. Not listened to in full | Full listening missing |
| E7 Sample rate | `d1d0ff5` | Wired headphones changed from 48 to 44.1 kHz. The run stopped and named the change | Music returned | Passed |
| E7 Default output | `d1d0ff5` | Changed from headphones to speakers. The run stopped and named the change | Music returned | Passed |
| E7 Disconnection | `d1d0ff5` | Headphones unplugged. The run stopped because the device could no longer be read | Music returned | Passed |
| E8 Wired headphones | `0b181bc` | Self-capture check passed. Output to input ratio 1.0, 0.1, 0 and 1.0. No discontinuities in 32.9 s | "It sounded good" | Listening details missing. No separate E1 run |
| E8 Bluetooth, HDMI, USB | | | | Unverified: no such device was available |
| E9 Sleep and wake | `0b181bc` | About 61 s of callbacks are missing, and they resumed after waking. Signal was captured again | The owner had to resume the player | Passed for short sleep, see note |
| E10 eqMac open, silent | `567f430` | Signal captured in all 50 readings, output 0, settings unchanged | Music went completely silent | Passed |
| E10 eqMac open, playback | `567f430` | Self-capture check passed. Output to input ratio 0.1, 0 and 0.1. No discontinuities in 26.2 s | Clean, and eqMac playback returned normally | Passed |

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
- **E2 timing:** the owner pressed a key on hearing the music, so each time includes human
  reaction and is an upper bound. An earlier round on `fa53fa2` also recovered in every case, but
  was not timed.
- **E9:** the gap is an estimate: 662,528 frames in 75.19 s leave 61.4 s without callbacks. The
  macOS power log (`pmset -g log`) shows software sleep at 11:30:41, entering "DarkWake", and a
  full wake at 11:31:42. That is not deep sleep. The run had one discontinuity and one overload.
  Their exact time was not recorded. Signal was captured for about 2 s after
  the player resumed. A first attempt was inconclusive because sleep had paused the music, yet
  the experiment reported "passed": it only checks that signal arrived at some point.
- **E10:** eqMac's device was the default output, and Sonora played on the headphones directly,
  always 20 dB lower. The first silent reading peaked at 1.09, above full scale. The other 49 were
  between 0.37 and 0.74. The cause is unknown. Two copies of the audio may have overlapped briefly.
- **eqMac was not recognized as virtual.** Its device reports a hardware transport, and its
  creator property names Core Audio. The experiment would have accepted it as a target. It now
  uses the plug-in that lists the device, and always refuses `com.bitgapp.eqmac.driver`. Virtual
  devices from other plug-ins are refused unless the operator wrongly confirms them as physical.
- **After these runs:** an audit found defects that the runs did not trigger. The code now goes
  silent before it logs the end of a run, checks settings after a failed start, and kills a stuck
  process even without a terminal. The E2 runs on `f1d3a80` include these changes. They
  did not trigger the failure cases themselves.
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

The callback time is **not** end-to-end latency. Processor use does not include work that macOS
does in its own audio process.

### Latency

**End-to-end latency was not measured.** It needs a loopback device or a microphone recording.
The devices declare the values below, in frames at 48 kHz. They were read once with a temporary
program that is not in the repository, from `kAudioDevicePropertyBufferFrameSize`,
`kAudioDevicePropertySafetyOffset`, `kAudioDevicePropertyLatency` and
`kAudioStreamPropertyLatency`. Their sum is an estimate of the output
side only. It leaves out capture and any delay added by the tap.

| Output | Buffer | Safety offset | Device | Stream | Sum |
| --- | --- | --- | --- | --- | --- |
| Built-in speakers | 512 | 74 | 70 | 690 | 1,346 frames, 28.0 ms |
| Wired headphones | 512 | 74 | 72 | 48 | 706 frames, 14.7 ms |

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
- Clock drift. It was not measured. The runs only show no timestamp discontinuities in E6.

## Architectures compared

| Option | For | Against | Evidence |
| --- | --- | --- | --- |
| **Process tap and output in one private aggregate device** | Installs nothing. One callback reads and writes, so no buffer is needed between two clocks | Needs permission. Must be rebuilt when the output changes. A global tap also takes audio that applications send to other outputs | Tested here |
| Process tap with separate capture and output devices | The output can change without rebuilding capture | Two callbacks and two clocks need a ring buffer and drift correction in Sonora | Not tested |
| Virtual audio device (audio server plug-in) | The approach that eqMac uses. Works without tap permission | Installs to `/Library/Audio/Plug-Ins/HAL`, which needs administrator rights and, according to Apple, a restart. Changes the default output | Researched only |
| Aggregate device without a tap | Can combine physical devices | Does not capture what other applications play | Researched only |

That a global tap also takes audio sent to other outputs is inferred from its definition. It was
not tested.

## Security, privacy and distribution

- Capture needs `NSAudioCaptureUsageDescription` and the user's permission.
- The experiment keeps only numbers: levels, counters and device settings. It stores no audio.
- It ran from a locally signed app bundle. Rebuilding changes that signature. How macOS treats the
  permission after a rebuild was not studied.
- An App Store or sandboxed build was not considered.

## Risks

| Risk | Current answer |
| --- | --- |
| A denied permission mutes the Mac | Known defect of the design. The product must handle it first |
| Sonora hangs while the original is muted | Two independent deadlines in the experiment. The product needs its own watchdog |
| Volume jumps or clicks when the gain changes | Changes were instant here and none was reported. The DSP engine should ramp them |
| Another equalizer processes the same audio | A short, quiet test with eqMac worked. The order of processing is unknown |
| A future macOS changes tap behavior | Keep routing behind one module, and repeat these experiments |

## Recommendation

Complete the missing evidence first. If it passes, adopt the private aggregate device with a
process tap as the routing design, under the conditions in the summary. [ADR-0002](ADR/ADR-0002-audio-routing.md) proposes this decision. Do not install a
driver unless one of the untested outputs shows that this design cannot work.

## Next validation

1. Repeat E4 and E6 on the built-in speakers with the owner listening throughout.
2. Start with a tap that does not mute, detect signal, and only then mute.
3. Repeat E1, E3, E4 and E6 on Bluetooth, HDMI and an external interface.
4. Repeat the main cases on macOS 14.2 or raise the deployment target.
5. Measure end-to-end latency with a loopback device.
6. Test deep sleep, and playback for several hours.

## Sources

- macOS SDK 27.0: `AudioHardwareTapping.h` (process taps, from macOS 14.2), `CATapDescription.h`
  (mute behavior and exclusion) and `AudioHardware.h` (private aggregates do not persist across
  launches of their creator, and their destruction is asynchronous).
- [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
- [NSAudioCaptureUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription)
- [Creating an Audio Server Driver Plug-in](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)
