---
title: Audio Engine with Basic Equalizer - Plan
type: feat
date: 2026-12-29
topic: audio-engine-equalizer
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# Audio Engine with Basic Equalizer - Plan

## Goal Capsule

- **Objective:** The project owner hears their music with stronger bass on wired headphones and AirPods, and never loses sound because of Sonora.
- **Means:** An audio engine built on the routing design from M1, with a basic equalizer, started from the terminal (KTD1, KTD6).
- **Product authority:** The project owner approves the plan, the result and any merge to `main`. Effects and the app interface are not active scope.
- **Authority order:** Requirements decide behavior. Key technical decisions decide mechanism. Units override neither.
- **Execution profile:** U1 and U2 are experiment work. Production code (U3 to U7) starts only after the owner accepts or changes ADR-0002 at the end of U2.
- **Stop conditions:** Stop and ask the owner if opening Sonora lowers AirPods quality while no application uses a microphone, if the captured audio cannot be told from a microphone, or if original audio does not return after any exit.
- **Finish:** The implementer opens the pull request. Only the owner approves the merge.

---

## Product Contract

### Summary

M2 turns the M1 experiment into an engine that plays all Mac audio through an equalizer preset. It follows the owner between wired headphones and AirPods, steps aside during calls by default, and returns normal sound if anything fails. It has no window yet.

### Problem Frame

The owner uses eqMac today. They find it hard to understand and paid at every step, and it still does not sound the way they want. On headphones, the bass lacks impact and the music sounds closed in.

M1 showed that Sonora can sit between applications and the output on one Mac, but only as an experiment. It stops when the output changes. If the audio permission is missing, it leaves the Mac silent. It has never run with Bluetooth, which the owner uses for music and calls. An equalizer on that base would not be usable day to day.

### Key Decisions

- **Deliver the engine and a basic equalizer together.** (session-settled: user-directed — chosen over an engine alone or an engine with a minimal app: the owner should hear a difference when M2 ends.) Governs R1, R2, R3.
- **Step aside during calls by default, with a setting to stay on.** (session-settled: user-directed — chosen over always stepping aside: each person decides.) Governs R12, R13.
- **Prove Bluetooth and missing-permission behavior before building the rest.** (session-settled: user-approved — chosen over building the engine first: either one could change the design.) Governs R6, R9.
- **Close M2 with one supervised test session.** (session-settled: user-directed — chosen over three days or a week of daily use: it closes sooner, and problems that need hours to appear may remain.) Governs R17.
- **Keep the macOS 14.2 target without claiming that it works.** (session-settled: user-approved — chosen over requiring macOS 26 or testing 14.2 now: no Mac with 14.2 is available.) Governs R18.
- **Return the original audio after a few seconds of silence.** (session-settled: user-approved — chosen over staying muted during pauses: Sonora cannot tell a pause from lost capture, so a moment without the equalizer after a pause is accepted.) Governs R19.
- **Prevent distortion by lowering the overall level.** Boosted bass needs room below full scale. (session-settled: user-approved — chosen over keeping the volume and risking distortion: the owner can raise the Mac volume.) Governs R4.

### Actors

- A1. **Project owner:** listens, grants permission, changes devices and approves the result.
- A2. **Sonora:** captures, equalizes and plays the audio, or leaves it alone.
- A3. **Other applications:** play audio or use a microphone.

### Requirements

**Equalizer**

- R1. All Mac audio that Sonora captures plays with the selected preset applied.
- R2. The owner selects a preset in the existing file format, and the repository includes one that strengthens bass.
- R3. The owner can turn the equalizer off and on during playback to compare.
- R4. A preset that boosts frequencies does not make the output exceed full scale.
- R5. Changing the preset or turning the equalizer on or off causes no audible click or sudden jump in volume.

**Sound is never lost**

- R6. Sonora does not mute the original audio until it has confirmed that it can capture it.
- R7. When Sonora stops, fails or is killed, the original audio returns without any action from the owner.
- R19. When Sonora receives only silence for a few seconds while the original is muted, it returns the original audio and confirms capture again before equalizing.
- R8. If an output is not supported, Sonora leaves its audio unchanged and says why.

**Outputs**

- R9. Playback works on the built-in speakers, wired headphones and AirPods (3rd generation).
- R10. When the output changes, disconnects or changes its sample rate, Sonora continues on the new output without being restarted.
- R11. After the Mac wakes, Sonora continues without being restarted.

**Calls**

- R12. By default, Sonora leaves the audio unchanged while any application uses a microphone, and then resumes.
- R13. A setting keeps the equalizer on while a microphone is in use, unless the output is then unsupported and R8 applies.
- R14. Sonora never plays microphone audio through the output.

**Control and evidence**

- R15. The owner starts, stops and configures Sonora from the terminal, which shows whether it is equalizing, stepping aside or stopped, and why.
- R16. Audio content is never stored or sent anywhere.
- R17. A supervised session checks every case in the success criteria, and the report states what was not tested.
- R18. The documentation names the macOS versions and outputs that were tested, and claims support for no others.

### Key Flows

- F1. Start
  - **Trigger:** A1 starts Sonora with a preset.
  - **Actors:** A1, A2
  - **Steps:** Sonora checks the output and confirms capture while the original still plays. It then mutes the original and plays the equalized audio.
  - **Outcome:** A1 hears the preset, or keeps hearing normal audio and sees the reason.
  - **Covered by:** R1, R2, R6, R8, R15
- F2. Change of output
  - **Trigger:** A1 connects or removes headphones.
  - **Actors:** A1, A2
  - **Steps:** Sonora goes silent on the old output, then starts on the new one.
  - **Outcome:** The equalizer continues there, or normal audio plays if that output is not supported.
  - **Covered by:** R8, R9, R10
- F3. Call
  - **Trigger:** An application starts using a microphone.
  - **Actors:** A1, A2, A3
  - **Steps:** Sonora follows the setting in R12 or R13. When no application uses a microphone, normal operation resumes.
  - **Outcome:** The call works as it would without Sonora by default.
  - **Covered by:** R12, R13, R14

```mermaid
stateDiagram-v2
    [*] --> Checking
    Checking --> Equalizing: capture confirmed
    Checking --> Checking: no signal, permission may be missing
    Checking --> Unchanged: unsupported output, or capture keeps failing
    Unchanged --> Checking: output changes, wake, owner request or timed retry
    Equalizing --> Checking: output, rate or wake changes, or only silence arrives
    Equalizing --> SteppedAside: microphone in use, default setting
    SteppedAside --> Checking: microphone free
    Checking --> SteppedAside: microphone in use, default setting
    Equalizing --> Unchanged: recovery keeps failing
    Equalizing --> [*]: stop, or original audio cannot be released
```

In every state except Equalizing, the original audio plays.

### Acceptance Examples

- AE1. **Covers R6.** **Given** permission was denied and music is playing, **when** Sonora starts, **then** the music keeps playing and Sonora explains how to grant permission.
- AE2. **Covers R6.** **Given** permission is granted but nothing is playing, **when** Sonora starts, **then** it waits without muting anything and begins equalizing after playback starts.
- AE3. **Covers R10.** **Given** music plays on AirPods, **when** A1 takes them out of use and connects wired headphones, **then** the equalized music continues on the wired headphones.
- AE4. **Covers R12.** **Given** the default setting, **when** a call starts on AirPods, **then** the call sounds as it does without Sonora, and the equalizer returns after it ends.
- AE5. **Covers R12.** **Given** the default setting, **when** A1 dictates or records a voice note, **then** Sonora also steps aside.
- AE6. **Covers R13.** **Given** the setting to stay on, **when** a call starts, **then** the call audio is equalized, or it stays unchanged with a stated reason if that output is unsupported during the call.
- AE7. **Covers R4.** **Given** a preset with strong bass and music near full scale, **when** it plays, **then** measured output has no clipped samples.
- AE9. **Covers R19.** **Given** Sonora is equalizing, **when** A1 pauses the music for a minute and resumes it, **then** the music is audible at once and the equalizer returns shortly after.
- AE8. **Covers R7.** **Given** Sonora is equalizing, **when** its process is killed, **then** the original audio returns by itself.

### Success Criteria

- On a song that the owner knows well, they hear clearly stronger bass without distortion, on wired headphones and on AirPods.
- In one session, switching between those headphones, a call, a sleep and wake cycle, denied permission and a forced kill never leave the Mac silent.
- An independent reviewer can trace each claim in the report to a measurement or to what the owner heard.

### Scope Boundaries

**Deferred for later**

- An app window, a menu bar icon and a preset editor.
- Spatial, room and widening effects, equal loudness between songs, and corrections for specific headphone models.
- Equalizing music but not the call at the same time.
- Support claims for macOS 14.2, HDMI and USB outputs.
- Signing and distribution.

**Outside this product's identity**

- Dolby or any other licensed effect, or using its name.
- A control that claims to restore quality lost in compression or a low sample rate.
- Installing an audio driver, unless evidence shows that a required output cannot work without one.

<!-- ce-section: work-relationships -->
### How This Work Fits Together

This plan covers the engine and the basic equalizer. The list below is the current understanding, not a committed roadmap.

- **Audio engine and basic equalizer:** this plan.
  - **Effects:** Depends on this engine. The owner wants an ambient or spatial effect because the equalizer only partly fixes music that sounds closed in. Still to decide: which effect comes first.
  - **App interface:** Depends on this engine. Can proceed independently of effects. It must be easy to understand, because that is one of the owner's complaints about eqMac.
  - **Distribution:** Depends on the app. Still to decide: the license and the oldest supported macOS.

### Dependencies / Assumptions

- The owner is present for every run that mutes or plays audio, as in M1.
- Assumption: the owner's AirPods are the 3rd generation. The model was not checked.
- The routing design worked with one pair of AirPods in U2. Other Bluetooth devices are untested.
- In U2, the AirPods output dropped from 48 to 24 kHz while their microphone was in use.
- M1 found that a missing permission produces silence without an error. Silence alone therefore does not prove that permission is missing.
- Preset bands have a frequency, gain and Q, but no filter type. M2 does not change the file format.

### Outstanding Questions

**Deferred to Implementation**

- Whether AirPods expose input streams on their output device. Answered in U2: the pair tested has none. Affects R9, R14.
- Whether macOS reports a missing permission. Answered in U2: writing the tap description returned an error without permission. Apple does not document it, so it only improves the message. Affects the message in AE1, not the safety rule in R6.
- Whether system processes hold a microphone open all the time. U2 lists them (KTD7). Affects R12.
- The final time limits. The starting values are in the timing table, and U2 may correct them.

### Sources / Research

- `Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md`: evidence, conditions and untested cases.
- `Documentation/ADR/ADR-0002-audio-routing.md`: accepted routing design.
- `Documentation/ARCHITECTURE.md`: planned modules and dependency direction.
- `Packages/SharedModels/EqualizerPreset.swift` and `Packages/SharedModels/EqualizerBand.swift`: preset values and limits.
- `Experiments/AudioRouting/`: evidence code. Production modules must not depend on it.
- macOS SDK 27.0: `CATapDescription.h` (mute modes), `AudioHardware.h` (process input and output state, tap description, aggregate input channels).
- [Audio EQ Cookbook](https://www.w3.org/TR/audio-eq-cookbook/): peaking filter formulas.
- [Report of a tap that turns silent](https://developer.apple.com/forums/thread/825780): one developer's unanswered report, not confirmed by Apple.
- [Possible permission check](https://developer.apple.com/forums/thread/863750): seen only in search results, because the page could not be read. U2 tests it.
- [Possible tap level change](https://developer.apple.com/forums/thread/806799): also seen only in search results.

---

## Planning Contract

**Product Contract preservation:** Changed with the owner's approval: R19 and AE9 added, and R13 and AE6 now allow an unsupported output during a call. The ADR-0002 decision moved to the end of U2. The state diagram now matches AE1, AE2 and R19. Everything else is unchanged.

### Key Technical Decisions

- KTD1. **Keep the M1 routing design, with the second tap of KTD2.** One private aggregate device holds a private global tap and the default physical output, with the output as clock. U2 confirmed it with one pair of AirPods. Governs R1, R9.
- KTD2. **Confirm capture with an unmuted tap, then mute with a second one.** (Changed after U2, accepted by the owner with ADR-0002: the first session keeps running, and a second private tap and aggregate device mute the original. The callback of the first one goes silent if the second one stops or captures no sound within 2 s. Rebuilding with one muting tap is the fallback if the second device fails on speakers or wired headphones.) Sonora plays silence while it confirms, so the original is heard only once. Signal must hold for one second first, so a short notification does not mute anything. While there is no signal, Sonora stays in Checking, shows the permission hint and reopens the unmuted session from time to time, in case permission was granted. The second tap uses `mutedWhenTapped`, the only mode whose recovery after a kill was tested in M1. Changing the mute mode of a live tap was slower in U2 (343 ms), so it is not used. (session-settled: user-approved — chosen over relying on permission detection: Apple documents none, so Sonora waits for real audio and says permission may be missing.) Governs R6.
- KTD3. **Use one recovery path for every interruption.** Output, rate, wake, microphone, lost capture and stalled callbacks all release the whole session, wait for events to settle, and return to Checking. Releasing first gives the original back while Sonora decides. One developer reports taps that turn silent mid-session and recover only after a full rebuild. Coalescing also handles a call on AirPods, which can change the microphone, output and rate together. If any step that releases a muting session fails, the original could stay muted while the engine looks healthy. Sonora then reports the step and ends its process, and never opens another session. Governs R7, R10, R11, R19.
- KTD4. **Pause recovery when it keeps failing.** A failed attempt is any session, confirming or muting, that does not open, or a muting session that ends within 30 seconds for an unplanned reason. An owner request, a microphone, a change to a different output, and silence after at least 5 seconds of sound do not count, because they are normal use. Waiting for playback or permission does not count either. After three in a row, Sonora stays Unchanged with a reason. It tries once more after 60 seconds. If that attempt also fails, it waits until the output becomes a different device, the Mac wakes or the owner asks. Those events also allow an earlier attempt. Thirty seconds of uninterrupted equalizing reset the count. This also stops a loop in which opening Sonora itself changes the AirPods. Governs R7, R8.
- KTD5. **Play only a stream proven to be the tap.** The M1 rule stays: refuse a device whose own input streams are present. If AirPods have them, U2 tests a request for zero input channels for that device in the aggregate. The output is accepted only if the resulting layout holds nothing but the tap. U5 adopts this only if U2 proves it. Governs R8, R14.
- KTD6. **Build two production modules, one C target and one executable.** `AudioRouting` holds Core Audio devices, tap and session. `AudioEngine` holds states and recovery. `RealtimeAudio` is the C callback. `SonoraCLI` is the terminal program. The planned `AudioCapture` module is dropped because one aggregate device does capture and output together. `AudioMonitoring` waits until it has real code. The engine reports state as values and does not print, so a later app can use it. M1 code is adapted, not imported. Governs R15.
- KTD7. **Treat a microphone as in use when another process runs input on a real input device.** The process flag alone is not enough: a program reading a tap or a virtual device may also set it. Sonora excludes itself and devices known to be virtual. An unknown device counts as a microphone, which is the safe error. Governs R12.
- KTD8. **Equalize with peaking filters and change each band on its own.** Each band is one peaking biquad from the W3C Audio EQ Cookbook, in double precision. Swift computes it to find the level, and the C callback computes it again while a change runs. A test compares both. Single precision gives a wrong level for some valid low bands. In a preset change or with the on/off switch, each band moves its gain in even steps of decibels. A new band starts at 0 dB, where the filter changes nothing, and one that leaves ends there. "Off" has flat bands and the active preset's applied preamp, so the switch changes the tone and not the level. It is therefore quieter than Sonora stopped. The level moves in the same way, so it does not jump. Mixing two sounds was rejected, both for whole presets and for each band: filters shift the phase, so common presets cancelled some tones by more than 25 dB, or by several decibels with one mix per band. In the changes measured with bands up to 12 dB, a tone stays within about 1 dB of its levels before and after, and moving stronger bands can pass them by about 3 dB for a moment. Bands keep their order by frequency, so changing one leaves the others alone. Presets so extreme that they need more than 2 s can pass that, by 6 dB in the worst case measured, and the limiter contains it. Starts and planned stops fade as well. Bands at or above half the sample rate are skipped and reported, because some outputs may use low rates. So are bands within 0.0001 radians per sample of that limit or of 0, where rounded coefficients can boost instead of cut. Governs R1, R3, R5.
- KTD9. **Prevent clipping in two steps.** The applied preamp is the lower of the preset's value and the negative of the combined band peak. Phase shifts and input above full scale can still exceed the limit, so a stereo-linked limiter with instant attack and slow release guarantees a ceiling just below full scale. Its activity is counted. A constant bound that covers every signal would reduce the volume much more. Governs R4.
- KTD10. **A separate watchdog ends the process if the control loop hangs.** M1 showed that audio returns when the process ends. The watchdog uses a clock that stops during sleep. Stalled callbacks are a different case and use KTD3. Governs R7.
- KTD11. **Run in the foreground from a signed app bundle, with typed commands.** M1 captured nothing from the bare executable. The launcher opens the bundle and forwards commands through standard input. Closing the terminal ends that input, which stops Sonora. The microphone setting is a start option and a command, and is not saved between runs. Governs R13, R15.
- KTD13. **Never mute on old information.** Observation starts before the target is chosen. The output, rate, streams, microphone use and any stop request are read again immediately before each device start, and once after it. Any difference cancels the attempt through KTD3. Governs R6, R10, R12.
- KTD12. **Confirm capture only while another process runs output.** Otherwise Sonora waits without running audio, so it does not keep the Mac or the AirPods active for nothing. Governs R6.

### High-Level Technical Design

```mermaid
flowchart TB
    CLI[SonoraCLI] --> Engine[AudioEngine: states and recovery]
    CLI --> Presets[PresetManager]
    Engine --> Routing[AudioRouting: devices, tap, session]
    Engine --> DSP[SonoraDSP: coefficients and headroom]
    Engine --> Models[SharedModels]
    Presets --> Models
    DSP --> Models
    Routing --> RT[RealtimeAudio: C callback]
    Engine --> RT
```

The C callback processes audio in this order:

```mermaid
flowchart TB
    In[Tap stream] --> Clean[Replace invalid samples, measure input]
    Clean --> Bands[Bands in series, each moving from its old filter to its new one]
    Bands --> Level[Preamp]
    Level --> Fade[Start and stop fade]
    Fade --> Limit[Limiter]
    Limit --> Out[First output pair]
```

A normal start and a later interruption:

```mermaid
sequenceDiagram
    participant O as Owner
    participant E as Engine
    participant R as Routing session
    participant M as macOS audio
    O->>E: start with preset
    E->>R: open unmuted session, output silence
    R->>M: tap and aggregate
    M-->>E: signal arrives
    E->>R: open a second session that mutes
    M-->>E: its first callback runs
    E->>R: fade in the preset
    M-->>E: output, rate, wake or microphone event
    E->>R: silence and release
    Note over M: original audio is audible
    E->>E: wait until events settle, then check again
```

**Starting time limits**

| Limit | Value | Reason |
| --- | --- | --- |
| Silence before returning the original | 3 s | Longer than most gaps inside a song |
| Signal needed before muting | 1 s | Same value as M1. Filters out most short sounds |
| Reopening the unmuted session without signal | 30 s | Picks up a permission granted meanwhile |
| Failed attempts before pausing | 3 | Limits repeated short silences |
| Pause before the single timed retry | 60 s | Recovers from a temporary problem without repeated silences |
| Stable equalizing that resets the count | 30 s | Catches loops that briefly capture signal |
| Settling after an event | 0.5 s | Groups events from one device change |
| Return of the equalizer after an output change | 3 s after macOS selects the output | Provisional goal for R10 |
| Hint that permission may be missing | 5 s of silence while another process runs output | Playback may also be paused, so it is only a hint |
| Preset change | 300 ms, or up to 2 s with narrow, low bands | Smooth, but quick enough to compare presets. Narrow filters need time to follow |
| Signal in the second session after its first callback | 2 s, noticed up to 0.1 s later | Otherwise the original may still be audible |
| Stalled callback | 2 s without a call after the device starts | Well below the hang limit, so the session is rebuilt first |
| Removal of a band that ended at 0 dB | When it is inaudible | Its remainder fades with a time constant of 0.1 s. A new preset does not wait for it unless too many bands are left |
| Control loop hang | 10 s | Bluetooth calls into Core Audio can be slow |

### Assumptions

- Only exact zeros, or levels below the M1 signal threshold, count as silence. A long quiet passage may briefly return the original audio.
- macOS exposes AirPods playback as an output device that belongs to an Apple plug-in, so the M1 output policy accepts it. U2 checks this.
- A preset holds at most 32 bands in the engine. The file format has no limit, so the engine rejects a longer preset with a clear reason.
- The typed-command interface is temporary. The app milestone replaces it.

### Sequencing

U1 and U2 come first and use experiment code only. The owner then decides on ADR-0002. U3 to U7 then follow in order. U3 and U4 need no audio hardware. U8 closes the milestone.

### Risks

| Risk | Response |
| --- | --- |
| Opening an aggregate with AirPods activates their microphone and lowers quality | U2 checks it first. It is a stop condition |
| The gap between the unmuted and muted sessions is unpleasant | Measure it in U2, then consider the alternative in KTD2 |
| The tap lowers or changes the level on some outputs | Compare a flat preset with Sonora stopped, in U8 |
| A system process always holds a microphone, so Sonora never equalizes | U2 lists the processes. An exception needs the owner's approval and a recorded reason |
| Input forwarded to the app bundle does not end when the terminal closes | U7 checks it first. The M1 launcher signals are the fallback |
| The limiter is audible on strong presets | Count its activity, and lower the bundled preset if it works constantly |
| Problems that need hours to appear are missed | Accepted by the owner. The report says so (R17) |

### Output Structure

```text
Packages/
├── RealtimeAudio/     C callback, filters, limiter, counters
├── AudioRouting/      devices, output policy, microphone use, session
└── AudioEngine/       states, recovery, program preparation
Apps/SonoraCLI/        terminal program, launcher, Info.plist, guide
Presets/               bundled bass preset
Tests/
├── RealtimeAudioTests/
├── AudioRoutingTests/
└── AudioEngineTests/
```

---

## Implementation Units

### U1. Proof tools for AirPods and permission

- **Goal:** Give the experiment what U2 needs, without production code.
- **Requirements:** R6, R9, R12, R14, R16
- **Dependencies:** None
- **Files:** `Experiments/AudioRouting/RoutingSupport/`, `Experiments/AudioRouting/RoutingExperiment/`, `Experiments/AudioRouting/README.md`, `Tests/AudioRoutingExperimentTests/`
- **Approach:**
  1. Add an unmuted, silent run mode (KTD2).
  2. Add a run that confirms with an unmuted tap, rebuilds with a muting tap and records four times: release of the first session, start of the muting device, first captured signal and first nonzero output.
  3. Extend the read-only snapshot with input and output streams, sample rate, and each process that runs input or output with its devices.
  4. Record the target's streams and rate before, during and after a run.
  5. Add an option that requests zero input channels for the output, and accept that output only if the resulting layout holds nothing but the tap (KTD5).
  6. Add a run that changes a live tap from unmuted to `mutedWhenTapped` (KTD2).
  7. Add a bounded run that releases and reopens the muting session several times in one process, following the default output.
  8. Add the unconfirmed permission check: write a tap's own description back to it and record the returned status.
- **Patterns to follow:** `ExperimentCommand`, `SessionDirector` and `CleanupStack` in the experiment.
- **Test scenarios:**
  - An unmuted run never requests playback of captured audio.
  - The rebuild starts only after signal arrives. Without signal, the run ends as inconclusive and never mutes.
  - A failure while opening the muting session releases everything and reports the step.
  - A process that runs input on Sonora's own aggregate is not listed as microphone use.
  - An output with input streams is accepted only with the zero-input option and a layout that holds just the tap. Every other layout is refused.
  - A failed release during the repeated run ends the run instead of opening another session.
  - Existing experiment tests still pass.
- **Verification:** The new modes build and the deterministic tests pass. No audio has been run without the owner.

### U2. Supervised proofs and routing decision

- **Goal:** Learn whether the design works with AirPods and without permission, before building on it.
- **Requirements:** R6, R7, R9, R10, R11, R12, R14, R18, F1, AE1
- **Dependencies:** U1
- **Files:** `Documentation/M2-AUDIO-ENGINE.md`, `Documentation/ADR/ADR-0002-audio-routing.md`
- **Approach:** Run the cases in order with the owner present and the volume low. Stop at the first stop condition in the Goal Capsule. If P1 finds input streams, use the zero-input option in the other AirPods cases, starting with a silent run.

| Case | Question | Evidence |
| --- | --- | --- |
| P1 AirPods snapshot | Do they expose input streams, and at what rate? | Read-only listing |
| P2 AirPods, unmuted and silent | Does Sonora lower their quality? | Rate and streams before and during, and what the owner hears |
| P3 AirPods, M1 playback | Does the M1 path work on them? | Self-capture check, level ratios, discontinuities |
| P4 Confirm, then mute | How long is the gap, and is there an echo? | The four recorded times, reported as an internal interval, and separately the gap the owner hears |
| P5 Permission denied, unmuted | Does the music keep playing? Does the unconfirmed check report anything? | What the owner hears, returned status, same check with permission granted. Then whether an open session starts to receive sound when permission is granted |
| P6 Microphone use | Which processes and devices appear when idle, dictating and in a call? | Snapshots, with eqMac closed and open |
| P7 AirPods during a call | What happens to rate and channels? | Snapshots before, during and after |
| P8 Kill on AirPods | Does the original return? | Time until the owner hears it |
| P9 Repeated rebuild in one process | Can one process rebuild again and again? | At least ten rebuilds while switching between the three outputs, and one after sleep and wake. Signal in every session, no failed release, original audible after each |
| P10 Live mute change, only if the owner rejects the P4 gap | Is it shorter, and does a kill still return the original? | Transition time, and time until the owner hears the original after a kill |

- **Test scenarios:** Test expectation: none -- these are hardware experiments and stay outside CI.
- **Verification:** Every case has a result or a reason for being unverified. ADR-0002 reflects the evidence, and the owner has accepted or changed it. The timing table is corrected if the measurements require it.

### U3. Filter math and headroom

- **Goal:** Turn a preset and a sample rate into safe filter coefficients.
- **Requirements:** R1, R4, AE7
- **Dependencies:** U2
- **Files:** `Package.swift`, `Packages/SonoraDSP/`, `Tests/SonoraDSPTests/`, `Documentation/ARCHITECTURE.md`
- **Approach:** Follow KTD8 and KTD9. `SonoraDSP` gains a dependency on `SharedModels`. The result holds normalized coefficients, the applied preamp and the skipped bands. Find the combined peak by splitting frequency intervals until an upper bound of the gain is within 0.05 dB of a gain that was found. Then add 0.001 dB for coefficient rounding.
- **Execution note:** Write the response tests first, against values computed independently from the published formulas.
- **Patterns to follow:** Throwing functions and `DSPParameterError` in `Packages/SonoraDSP`.
- **Test scenarios:**
  - A 6 dB band measures 6 dB at its center and about 0 dB far from it.
  - A 0 dB band and an empty preset both give a flat response.
  - A cut and a boost with equal values cancel each other.
  - Two overlapping boosts lower the preamp by their combined peak, not by the larger one.
  - Two 6 dB, Q 20 bands at 15,989.9 and 15,990.1 Hz, at 32 kHz, give a combined peak of 10.26 dB, which lies between their centers.
  - A preset preamp already lower than needed is kept. Cuts alone do not raise the level.
  - Bands at and above half the sample rate are skipped and listed. The others still apply.
  - A 24 dB, Q 20 band at the largest value below 16 kHz, at 32 kHz, is skipped because its rounded filter is not stable. So is any band within the KTD8 margin, whatever its gain.
  - Extreme valid values (20 Hz, Q 20, 24 dB, 192 kHz) give finite, stable filters.
  - A zero, negative, infinite or NaN sample rate throws a typed error.
  - Thirty-three bands throw a typed error, and thirty-two do not.
- **Verification:** All responses match the independent values within a stated tolerance.

### U4. Real-time callback

- **Goal:** Apply programs to live buffers safely, without clicks or clipping.
- **Requirements:** R1, R3, R4, R5, R14, R16, AE7
- **Dependencies:** U3
- **Files:** `Package.swift`, `Packages/RealtimeAudio/`, `Tests/RealtimeAudioTests/`, `Documentation/ARCHITECTURE.md`
- **Approach:** Adapt the M1 callback and drop the marker tone. Add filters, preset changes, fade and limiter in the order of the design diagram. The control thread writes only the idle program and publishes it atomically. It never waits for the callback: it keeps only the latest pending program and checks later whether the change finished. Releasing the session discards pending programs. Bands appear from 0 dB and leave to it. Reset a program's filter state if it becomes invalid.
- **Execution note:** Write the buffer tests first with synthetic audio.
- **Patterns to follow:** `Experiments/AudioRouting/RealtimeCore/RealtimeCore.c` for layout checks, atomics and counters.
- **Test scenarios:**
  - A flat program returns the input unchanged when it is below the ceiling.
  - A filtered sine reaches the level that U3 predicts, in both channels and in both buffer layouts.
  - Splitting the same audio into different buffer sizes gives the same output.
  - Covers AE7. A full-scale signal through a 24 dB bass boost never exceeds the ceiling, including a phase-shifted worst case and input at 1.09.
  - Switching a preset or turning the equalizer off during a sine causes no sample step larger than a stated bound.
  - Turning the equalizer off keeps the active preset's level at frequencies its bands do not touch.
  - Between presets with different preamps, the level changes no faster than the stated limit.
  - A second change requested during another is applied afterwards, and the last request wins.
  - A 20 Hz, Q 20, 24 dB band at 192 kHz matches the level that U3 predicts.
  - Switching between two copies of the same bass program causes no audible dip, within a stated limit.
  - If callbacks stop before or during a change, the control side still returns at once and can release.
  - Start and planned stop fade from and to exact silence.
  - NaN and infinite input give finite output, and later valid audio plays normally.
  - An unexpected layout or frame count gives silence and one stop request.
  - Very small values after silence do not slow the filters or leave a residue.
- **Verification:** Tests pass. A review finds no allocation, lock, system call or logging in the callback. Worst-case time with 32 bands during a change is recorded and stays well inside one buffer period.

### U5. Devices and audio session

- **Goal:** Open, observe and release audio sessions on the supported outputs.
- **Requirements:** R6, R7, R8, R9, R12, R14
- **Dependencies:** U4
- **Files:** `Package.swift`, `Packages/AudioRouting/`, `Tests/AudioRoutingTests/`, `Documentation/ARCHITECTURE.md`
- **Approach:**
  1. Adapt the output policy, stream layout, property access and ordered cleanup from M1.
  2. Open a session as confirming (unmuted) or equalizing (muting), per KTD2.
  3. Report events as values: default output, rate, streams, disconnection, wake, microphone use, and whether another process runs output. This observation continues while no session is open.
  4. Apply KTD5, KTD7, KTD12 and KTD13 with the U2 evidence.
  5. Keep callback memory until the callback and listeners are confirmed removed. If they are not, never free it.
- **Test scenarios:**
  - Built-in, wired and AirPods descriptions recorded in U2 are accepted. eqMac, virtual, aggregate and unknown devices are refused with a reason.
  - A device with its own input streams follows KTD5 and is refused if the tap is ambiguous.
  - A mono output is refused with a reason.
  - Input by another process on a microphone counts as use. Input by Sonora or on a known virtual device does not. An unknown device does.
  - Another process that starts or stops output, or exits, produces an event. Sonora's own output does not.
  - A failure at each opening step releases the earlier steps in reverse order.
  - A failed release step is reported, the remaining steps still run, and the result tells the engine that release failed.
- **Verification:** Deterministic tests pass on a machine without audio devices. Hardware behavior is checked in U8.

### U6. Engine states and recovery

- **Goal:** Decide when to equalize, wait, step aside or give up.
- **Requirements:** R3, R6, R7, R8, R10, R11, R12, R13, R19, F1, F2, F3, AE1, AE2, AE3, AE4, AE5, AE6, AE9
- **Dependencies:** U3, U5
- **Files:** `Package.swift`, `Packages/AudioEngine/`, `Tests/AudioEngineTests/`, `Documentation/ARCHITECTURE.md`
- **Approach:** Keep the decisions in a value type that receives events and elapsed time and returns the next state and actions. A thin controller performs the actions and feeds the watchdog (KTD10). Follow KTD2, KTD3, KTD4, KTD12 and KTD13. Recalculate the program when the sample rate changes.
- **Execution note:** Write the state tests first. They need neither audio nor a clock.
- **Test scenarios:**
  - Covers F1 / AE2. Nothing plays, so no session opens. Playback starts, signal is confirmed, and only then a muting session opens.
  - Covers AE1. Another process runs output but only silence arrives. Sonora never mutes, and reports that permission may be missing or playback paused.
  - Covers F2 / AE3. An output change releases the session before anything else, then opens on the new output with a program for its rate.
  - Covers F3 / AE4 / AE5. A microphone starts and Sonora steps aside. It stops and Sonora checks again.
  - Covers AE6. With the setting on, a microphone alone changes nothing.
  - Microphone, rate and output events within the settling time cause one release and one decision.
  - A microphone already in use at start leads to stepping aside, without muting first.
  - Changing the setting during a call takes effect at once.
  - Covers AE9. Silence for the limit returns the original. Shorter silence does not.
  - Three failures in a row to open the confirming session lead to Unchanged. Waiting without signal does not.
  - A sound shorter than one second never opens a muting session.
  - Three failed attempts lead to Unchanged, including when each one captured signal before a rate or stall event.
  - Three quick pauses of the music, or three quick output switches, do not count as failures.
  - After the 60-second pause there is one attempt. If it fails, time alone never starts another.
  - A different output, a wake or an owner request allows a new attempt. A rate change on the same output does not. Thirty stable seconds reset the count.
  - An output, rate, microphone or stop event between confirmation and muting, or while a session opens, prevents or ends that session.
  - A failed release leads to process exit and never to a new session.
  - Without signal, the unmuted session reopens on schedule and signal then leads to equalizing.
  - A stalled callback causes a release before the watchdog fires, also during a preset change. A wake event causes one recovery.
  - An unsupported output gives a reason, and the next supported output resumes.
  - Turning the equalizer off and on, or changing the preset while not equalizing, applies at the next start.
  - A stop request from every state ends with the session released.
  - The watchdog fires after its limit without progress, and not during simulated sleep.
- **Verification:** Every state and event pair has a defined result, and no path reaches a muting session without confirmed signal.

### U7. Terminal program and bass preset

- **Goal:** Let the owner use Sonora with short, clear commands.
- **Requirements:** R2, R3, R7, R13, R15, R16
- **Dependencies:** U6
- **Files:** `Package.swift`, `Apps/SonoraCLI/`, `Presets/bass-boost.json`, `Tests/PresetManagerTests/`, `Tests/AudioEngineTests/`, `AGENTS.md`, `README.md`, `Documentation/ARCHITECTURE.md`
- **Approach:** Follow KTD11. Commands cover preset, equalizer on and off, microphone setting, status and stop. Status, and a summary on stop, show the state, reason, output, skipped bands, limiter activity, highest output level and discontinuities. A documented test option simulates a control-loop hang, as in M1. The program reads the preset file, and `PresetManager` decodes it. The preset uses a wide low boost, and the owner tunes it by ear in U8 within the existing format.
- **Patterns to follow:** `Experiments/AudioRouting/run.sh` for the bundle, signature, single instance and forced stop. `Experiments/AudioRouting/test-launcher.py` for launcher checks.
- **Test scenarios:**
  - The bundled preset decodes, has a positive low-frequency gain and needs a negative applied preamp.
  - Each valid command maps to one engine request. An unknown command explains the valid ones and changes nothing.
  - A missing, malformed or invalid preset gives a specific message, and the current preset keeps playing.
  - The hang option is off by default, and status includes every counter that U8 needs.
  - End of input requests a clean stop.
  - With a stand-in program, closing the terminal, interrupting and a hang each end the process.
- **Verification:** A clean checkout reaches a working start using only the guide. The bundle shows its own permission prompt.

### U8. Supervised session and report

- **Goal:** Show that the milestone works for the owner and state its limits.
- **Requirements:** R1, R4, R5, R7, R9, R10, R11, R12, R13, R17, R18, R19, F1, F2, F3, AE1 to AE9
- **Dependencies:** U7
- **Files:** `Documentation/M2-AUDIO-ENGINE.md`, `Documentation/ARCHITECTURE.md`, `README.md`
- **Approach:** Run one session with the owner. Record measurements separately from what the owner heard.

| Case | Passes when |
| --- | --- |
| S1 Bass preset on speakers, wired headphones and AirPods | The owner hears clearly stronger bass without distortion on both headphones, and playback works on the speakers |
| S2 Flat preset with a 0 dB preamp compared with Sonora stopped | The owner hears no change in level or tone |
| S3 Equalizer on and off, and preset changes | No click or jump |
| S4 Strong preset with loud music | No audible distortion. The counters show how often the limiter worked, which by design keeps every sample below full scale |
| S5 Switching between all three outputs, and unplugging | The equalizer returns within the limit, without a restart |
| S6 Rate change | The equalizer returns without a restart |
| S7 Start with nothing playing, play, pause for a minute and resume | Nothing is muted while waiting. The equalizer starts after playback does. After the pause, music is audible at once and then equalized |
| S8 Call and dictation, with the default setting | Both work as without Sonora, and then the equalizer returns |
| S9 Call with the setting to stay on | Equalized, or unchanged with a reason |
| S10 Sleep and wake | The equalizer returns without a restart |
| S11 Permission denied | Music never stops, and the message explains what to check |
| S12 Stop, closed terminal, forced kill and simulated hang | The original returns by itself |
| S13 Twenty minutes of continuous music on AirPods | No dropouts heard, and discontinuities recorded |

- **Test scenarios:** Test expectation: none -- hardware session, outside CI.
- **Verification:** Each case has a result with its commit. The report lists untested cases, including long use, HDMI, USB and macOS 14.2.

---

## Verification Contract

| Gate | Applies to | Done when |
| --- | --- | --- |
| `swift package resolve`, `swift build`, `swift test` | U1, U3 to U7 | All succeed from a clean build, including existing tests |
| Existing CI workflow, unchanged | Pull request | Passes without audio devices or permission |
| Supervised proofs P1 to P10 | U2 | Each has a result or a reason, and the owner has decided on ADR-0002 |
| Supervised session S1 to S13 | U8 | S1 to S12 pass. S13 passes or its limits are reported |
| `/sonora-review` and an independent Codex audit | Whole change | Valid blocking findings are fixed, and rejected ones have a reason |

If a required case fails, M2 stays open. The owner may instead accept a reduced scope, and the report records it.

## Definition of Done

- U1 to U8 meet their verification conditions.
- The Mac was never left silent in any case of U8.
- Production modules do not depend on `Experiments/`, and no empty module exists.
- Documentation matches the code and claims only tested systems and outputs.
- Abandoned attempts are removed from the diff.
- The pull request is open and not merged. The owner decides on acceptance.
