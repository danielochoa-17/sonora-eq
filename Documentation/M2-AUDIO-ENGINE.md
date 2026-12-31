# M2: audio engine proofs

## Summary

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

## Tested setup

| Item | Value |
| --- | --- |
| Dates | 2026-12-30 and 2026-12-31 |
| Commit | `7cd7b0e`. The second-tap runs used `4dbc1f7`, `aa22f8e` to play sooner, and `8c63b8b` for the last forced kill |
| Mac and system | Apple M3, macOS 27.2.1, SDK 27.0 |
| Outputs | AirPods, built-in speakers and wired headphones, 48 kHz, stereo |
| Other equalizers | eqMac application closed. Its driver was installed |
| Signing | Local ad-hoc signature |

## Results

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

## Notes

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

## Not verified

| Case | Reason |
| --- | --- |
| Sleep and wake | Another app kept the Mac awake on power. The log shows only "DarkWake" for 19 s, and the run detected no sleep. See the note on stalled callbacks. The final session of M2 (S10) must cover it |
| P6 in a call, dictating, or with eqMac open | Only one recording app was tried |
| P7 in a real call | Same reason |
| P10 forced kill | Not run, because P10 was not faster |
| Outputs that also have inputs (`--zero-input`) | No such device was available |
| Other AirPods or Bluetooth devices, HDMI and USB | Only one pair was tried |
