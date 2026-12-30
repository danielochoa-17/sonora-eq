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
- **Means:** An audio engine built on the routing design from M1, with a basic equalizer, started from the terminal.
- **Product authority:** The project owner approves the plan, the result and any merge to `main`. Effects and the app interface are not active scope.
- **Open blockers:** None for planning. ADR-0002 is still proposed, and the owner must accept or change it before implementation starts.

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
- R8. If an output is not supported, Sonora leaves its audio unchanged and says why.

**Outputs**

- R9. Playback works on the built-in speakers, wired headphones and AirPods (3rd generation).
- R10. When the output changes, disconnects or changes its sample rate, Sonora continues on the new output without being restarted.
- R11. After the Mac wakes, Sonora continues without being restarted.

**Calls**

- R12. By default, Sonora leaves the audio unchanged while any application uses a microphone, and then resumes.
- R13. A setting keeps the equalizer on while a microphone is in use.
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
    Checking --> Unchanged: no permission or unsupported output
    Unchanged --> Checking: output or permission changes
    Equalizing --> Checking: output, rate or wake changes
    Equalizing --> SteppedAside: microphone in use, default setting
    SteppedAside --> Checking: microphone free
    Equalizing --> [*]: stop or failure
```

In every state except Equalizing, the original audio plays.

### Acceptance Examples

- AE1. **Covers R6.** **Given** permission was denied and music is playing, **when** Sonora starts, **then** the music keeps playing and Sonora explains how to grant permission.
- AE2. **Covers R6.** **Given** permission is granted but nothing is playing, **when** Sonora starts, **then** it waits without muting anything and begins equalizing after playback starts.
- AE3. **Covers R10.** **Given** music plays on AirPods, **when** A1 takes them out of use and connects wired headphones, **then** the equalized music continues on the wired headphones.
- AE4. **Covers R12.** **Given** the default setting, **when** a call starts on AirPods, **then** the call sounds as it does without Sonora, and the equalizer returns after it ends.
- AE5. **Covers R12.** **Given** the default setting, **when** A1 dictates or records a voice note, **then** Sonora also steps aside.
- AE6. **Covers R13.** **Given** the setting to stay on, **when** a call starts, **then** the call audio is equalized.
- AE7. **Covers R4.** **Given** a preset with strong bass and music near full scale, **when** it plays, **then** measured output has no clipped samples.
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
- Assumption: the owner's AirPods are the 3rd generation. They remember buying them in 2021 or 2022.
- Assumption: the M1 routing design works with Bluetooth. No test supports this yet. If it fails, the owner decides how to change the scope.
- Assumption: macOS lowers playback quality on AirPods while their microphone is in use. The first Bluetooth test must confirm what changes.
- M1 found that a missing permission produces silence without an error. Silence alone therefore does not prove that permission is missing.
- Preset bands have a frequency, gain and Q, but no filter type. M2 does not change the file format.

### Outstanding Questions

**Deferred to Planning**

- How Sonora confirms capture without muting. Affects R6.
- How to tell captured audio from a microphone on an output that has both. M1 refused those devices. Affects R9, R14.
- How long the change to a new output may take, after the first measurements. Affects R10.
- Which M1 code becomes production code, and in which modules.

### Sources / Research

- `Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md`: evidence, conditions and untested cases.
- `Documentation/ADR/ADR-0002-audio-routing.md`: proposed routing design.
- `Documentation/ARCHITECTURE.md`: planned modules and dependency direction.
- `Packages/SharedModels/EqualizerPreset.swift` and `Packages/SharedModels/EqualizerBand.swift`: preset values and limits.
- `Experiments/AudioRouting/`: evidence code. Production modules must not depend on it.
