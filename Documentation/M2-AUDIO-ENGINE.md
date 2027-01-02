# M2: audio engine

## Summary

- **The engine and the terminal program worked with real audio on one Mac**, on one pair of
  AirPods and on the built-in speakers. The cases that ran passed, some of them in part.
- **M2 closes with a reduced scope.** On 2027-01-01 the owner accepted closing it on condition that
  the forced exits passed, and they did. This also sets aside the condition in
  [ADR-0002](ADR/ADR-0002-audio-routing.md) that sleep and a real call pass first. The remaining
  cases are listed under [Pending](#pending). The owner asked to run them once the graphical app
  exists.
- Calls, sleep and a denied permission are **not verified** with the engine. Do not rely on Sonora
  for daily use yet.

This report has two parts: the final session with the engine, and the earlier
[routing proofs](#routing-proofs) with the experiment.

## Final session

| Item | Value |
| --- | --- |
| Date | 2027-01-01 |
| Commit | `9d108bb` |
| Mac and system | Apple M3, macOS 27.2.1 |
| Outputs | AirPods and built-in speakers, 48 kHz |
| Other equalizers | eqMac application closed |
| Signing | Local ad-hoc signature |

"Measured" comes from the program's status lines and, for the forced exits, from the script that
ran the session. "Heard" is what the project owner reported. The
[plan](plans/2026-12-29-1819-feat-audio-engine-equalizer-plan.md) defines each case.

| Case | Measured | Heard | Result |
| --- | --- | --- | --- |
| S1 Bass preset | Highest output 0.71 of 1 on AirPods in the first 15 s. No discontinuities there or on the speakers | More bass on AirPods, and no distortion was mentioned with this preset. The speakers sounded fine | Passed on speakers, partly verified on AirPods, see note. Wired headphones pending |
| S3 On, off and preset changes | Seven changes applied. No discontinuities | The owner did not think there were clicks or jumps | Passed on AirPods |
| S4 Strong preset, 12 dB at 60 Hz | Highest output 0.69 of 1 in the second run. The limiter never acted in either run | The owner reported slight distortion in the first run, heard none in a second run made to look for it, and withdrew the report | Passed in part on AirPods, see note |
| S5 Change of output | AirPods to speakers and back. Equalizing again about 2 s after each change, without a restart | No doubled sound | Passed between these two. Unplugging pending |
| S7 Pause and resume | Sonora released the audio and waited about 33 s. Equalizing about 2 s after playback resumed | Music returned at once, perhaps with a tiny gap | Passed in part, see note |
| S12 Normal stop | Three runs reported a completed stop | Music continued normally after the first run | Passed |
| S12 Forced kill | Process gone 0.18 s after SIGKILL | Music returned by itself | Passed |
| S12 Closed terminal | Process gone 0.14 s later | Music returned by itself | Passed |
| S12 Simulated hang | The process ended about 11 s after the hang began | Music returned by itself | Passed |

Notes:

- **S1:** the owner was not asked about distortion with this preset on AirPods, only on the speakers.
- **S4:** the plan asks for loud music. The owner was asked to set the volume to about half, and
  the real level was not checked, so this does not show how loud music sounds. The limiter had nothing to do, and its behavior with real audio is
  untested.
- **S7:** the plan asks for a one-minute pause and for a start with nothing playing. The full length
  of the pause was not measured, and no run started with the music stopped.
- **S12:** the owner confirmed the three forced exits together. How long the Mac was silent after
  each one was not reported. That the watchdog ended the hang is inferred from the time: the
  launcher's own limit is 25 s, and it did not report a forced shutdown.

### Pending

| Case | Reason |
| --- | --- |
| S1 and S5 on wired headphones, and unplugging | No wired headphones at hand |
| S2 Flat preset compared with Sonora stopped | Deferred. The flat preset played, but was not compared |
| S4 Strong preset with loud music | Half volume was requested, and the real level was not checked |
| S6 Rate change | Deferred |
| S7 Start with nothing playing, and a full minute of pause | Deferred |
| S8 and S9 Calls and dictation | Deferred |
| S10 Sleep and wake | Deferred |
| S11 Permission denied | Deferred. Only the experiment covered it, in P5 |
| S13 Twenty minutes on AirPods | Deferred. The longest run lasted about two minutes |
| HDMI, USB, other Bluetooth devices and macOS 14.2 | Not available |
| Restart of the system audio service | Not tried. Whether Sonora recovers or ends is unknown |

## Routing proofs

These supervised runs asked whether the routing design from
[M1](M1-AUDIO-ROUTING-FEASIBILITY.md) also works with AirPods, and whether Sonora can avoid
muting the Mac when it has no permission. The [plan](plans/2026-12-29-1819-feat-audio-engine-equalizer-plan.md)
defines each case.

- On one Mac, the M1 path worked on one pair of AirPods. Their rate and channels
  did not change, and the owner heard no loss of quality.
- Without permission, an unmuted session left the original audible, and one call returned an error.
- One process followed the default output across AirPods, speakers and wired headphones.
- Sleep is **not verified**. The Mac did not fully sleep.
- The owner accepted [ADR-0002](ADR/ADR-0002-audio-routing.md) on 2026-12-31, with conditions.

### Proof setup

| Item | Value |
| --- | --- |
| Dates | 2026-12-30 and 2026-12-31 |
| Commit | `7cd7b0e`. The second-tap runs used `4dbc1f7`, `aa22f8e` to play sooner, and `8c63b8b` for the last forced kill |
| Mac and system | Apple M3, macOS 27.2.1, SDK 27.0 |
| Outputs | AirPods, built-in speakers and wired headphones, 48 kHz, stereo |
| Other equalizers | eqMac application closed. Its driver was installed |
| Signing | Local ad-hoc signature |

### Proof results

"Measured" comes from the experiment. "Heard" is what the project owner reported.

| Case | Measured | Heard | Result |
| --- | --- | --- | --- |
| P1 Snapshot | The AirPods are two devices. The output has no input streams and runs at 48 kHz, stereo. The microphone runs at 24 kHz, mono | | Passed |
| P2 Unmuted and silent | Signal for 20.2 s. Rate and streams did not change. No discontinuities | Nothing changed | Passed |
| P3 M1 playback | Self-capture check passed. Output to input ratio 1.0, 0.1, 0 and 1.0. No discontinuities in 55.0 s | Everything sounded right | Passed |
| P4 Confirm, then mute | 204 ms from starting the muting device to the first output | The owner asked for a shorter gap | Passed, gap noticeable |
| P5 Permission denied | Input stayed at 0. Writing the tap description returned `!hog`. With permission it returned 0 and signal arrived | The music kept playing | Passed, see note |
| P6 Microphone use | A recording app was listed as using the AirPods microphone. A music player was not | | Partly verified |
| P7 AirPods in use as a microphone | The output changed from 48 to 24 kHz. It stayed stereo, without input streams. It was back at 48 kHz after the recording | | Partly verified |
| P8 Forced kill | SIGKILL about 5 s into playback. No process left, settings unchanged | The original returned at once | Passed |
| P9 Repeated rebuild | 10 muting sessions in one process and 3 output changes. Signal in every session, no failed release | Never silent, never doubled | Passed, except sleep |
| P10 Live mute change | First output 343 ms after the request, with one discontinuity | Not reported | Slower than P4 |

### Second tap

The owner asked for a shorter gap than P4, so another way to mute was tried. The first session
keeps capturing without muting. A second tap, on its own private device, mutes the original.
Every run used the AirPods.

| Run | Measured | Heard | Result |
| --- | --- | --- | --- |
| In silence | The first session captured sound in 40 of 40 readings while the second one muted. No discontinuities | Completely silent | Passed |
| Play after the second tap captures sound | First output after 225 ms. Sound in 49 of 49 readings. No discontinuities | A gap similar to P4 | Passed, no improvement |
| Play after its first callback | First output after 76 ms. Sound in 49 of 49 readings. No discontinuities | Better, without echo | Passed |
| Forced kill, first attempt | First output after 59 ms. Sound stopped arriving after about 1 s, so the run ended by itself before the kill | | Inconclusive |
| Forced kill, playing after the first callback | SIGKILL about 5 s into playback. No process left, settings unchanged | The original returned at once | Passed |

Times start at the second device. Its first callback came after 38 to 54 ms, and captured sound
after 198 to 214 ms. Playing sooner is shorter than P4, which took 204 ms.

macOS does not report when the original goes silent. The owner heard no echo in one run, so an
overlap is still possible on other outputs. The second tap was not tried on speakers or wired
headphones.

### Silent interval by output

From starting the muting device to the first nonzero output, in P4, P9 and the sleep attempt. It
does not include the output's own delay. One interval of 2.7 s is excluded, because the player
was paused.

| Output | Interval |
| --- | --- |
| AirPods | 200 to 241 ms |
| Built-in speakers | 33 to 38 ms |
| Wired headphones | 30 to 35 ms |

### Proof notes

- **P5 status:** `!hog` is `kAudioDevicePermissionsError`. Apple does not document that writing a
  tap description reveals a missing capture permission. It happened in three runs on one Mac, so
  it can support the check for signal but not replace it.
- **P5 while running:** permission was granted about 3 s after a session started. The session
  stayed open for 36 s more and received only silence. A new process then captured signal. Opening
  a new session in the same process was not tried.
- **P9 first attempt:** the AirPods were disconnected by hand during confirmation. The run stopped
  before it muted anything.
- **P9 device list:** one read failed while the previous private device was disappearing. The
  experiment read it again and continued.
- **Stalled callbacks:** in the sleep attempt, one muting session ran only 259 callbacks in
  20.1 s, against about 1,890 in the others. For about 17 s Sonora muted the original and played
  nothing. The experiment still reported "passed", because signal had arrived at some point and no
  discontinuity was counted. The display was off, and the player had probably paused. The experiment
  now ends a session after about 1 s of stalled callbacks. The engine must do the same.
- **P10:** its time starts at the request to mute, and the P4 time starts at the device. They are
  not exactly comparable.

### Not verified by the proofs

| Case | Reason |
| --- | --- |
| Sleep and wake | Another app kept the Mac awake on power. The log shows only "DarkWake" for 19 s, and the run detected no sleep. See the note on stalled callbacks. S10 must cover it and is still pending |
| P6 in a call, dictating, or with eqMac open | Only one recording app was tried |
| P7 in a real call | Same reason |
| P10 forced kill | Not run, because P10 was not faster |
| Outputs that also have inputs (`--zero-input`) | No such device was available |
| Other AirPods or Bluetooth devices, HDMI and USB | Only one pair was tried |
