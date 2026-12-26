---
title: Audio Routing Feasibility - Plan
type: feat
date: 2026-12-26
topic: audio-routing-feasibility
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# Audio Routing Feasibility - Plan

## Goal Capsule

- **Objective:** The project owner can decide, from observed evidence, whether Sonora EQ can change the sound of a Mac without doubling it, breaking it or leaving it altered afterwards.
- **Means:** An isolated command-line experiment (KTD1, KTD2), a feasibility report and an architecture decision record.
- **Product authority:** The project owner approves the architecture, the milestone and any merge to `main`. The next milestone is not active scope.
- **Stop conditions:** Stop and ask the owner if ordinary playback does not return, if feedback or unexpected loudness occurs, or if progress needs a driver, administrator access, a signing identity or a CI change.
- **Execution:** The implementation agent builds and runs the work. The owner is present for every run that touches system audio.
- **Open blockers:** None. Implementation starts only after the owner approves this plan.

---

## Product Contract

### Summary

M1 delivers a command-line experiment that captures system audio, passes it through a Sonora callback and plays it on the physical output. It first leaves the audio unchanged, then applies a fixed attenuation to prove that the audible sound passes through Sonora. The report and ADR state what was observed and what remains unverified.

### Problem Frame

Every later milestone assumes that Sonora can sit between applications and the speakers. That assumption has not been tested. If it is wrong, the DSP engine and the app would be built on a design that produces doubled sound, feedback or silence. Successful compilation gives no evidence either way.

### Key Decisions

- **Try a Process Tap combined with the physical output in one private aggregate device first.** It installs nothing, and the SDK documents that a private aggregate does not persist across launches of its creator. (session-settled: user-approved — chosen over separate capture and output devices, and over a virtual driver: least invasive option, with one I/O cycle for capture and playback.) Governs R1, R2, R14.
- **Suppress the original audio only while Sonora reads it.** The intent is that ordinary playback returns when reading stops. Governs R4, R7, R8.
- **Test with eqMac closed, then run a short coexistence test.** (session-settled: user-directed — chosen over testing only with it closed or leaving it open: isolates the result and still covers coexistence.) Governs R9, R12.
- **Keep the experiment separate from production modules.** Its code is evidence, not the audio engine. Governs R15.

### Actors

- A1. **Project owner:** grants permission, listens, connects hardware and approves the result.
- A2. **Implementation agent:** builds and runs the experiment, and records evidence.
- A3. **Independent reviewers:** check the code and conclusions.

### Requirements

**Audio path**

- R1. Real system audio reaches a Sonora processing callback and then the selected physical output.
- R2. The experiment identifies the physical output explicitly and refuses a virtual device unless the coexistence test requests one.
- R3. The experiment offers unchanged pass-through and a fixed attenuation, and never raises the level.
- R4. The experiment shows whether the unprocessed original is suppressed while processed audio plays.
- R5. The experiment shows whether Sonora captures its own output.

**Safety and recovery**

- R6. Every run ends by itself after a bounded time and can be stopped earlier by the operator.
- R7. Normal playback returns after a normal stop, an interruption, a startup failure and a forced termination, or the failure is documented.
- R8. The experiment does not change the default output, volume or any persistent audio setting.
- R9. No driver, administrator privilege or paid signing identity is used without separate owner approval.
- R10. Audio content is never written to disk or sent anywhere. Only numeric measurements are kept.

**Evidence**

- R11. Each run reports callback frequency, buffer size, sample rate, channel count, processing time, missed deadlines or discontinuities, and CPU use where they can be observed.
- R12. Results cover the available output devices, device and sample-rate changes, sleep and wake, permission denial and eqMac coexistence. Untested cases are marked unverified.
- R13. Buffer duration and callback timing are never presented as end-to-end latency. If that latency is not measured, the report says so.
- R14. The report compares Process Taps, aggregate devices and virtual devices. It separates verified facts, observations, assumptions, estimates and unverified claims.

**Repository**

- R15. Experimental code is isolated from production modules, adds no external dependency and leaves existing tests healthy.
- R16. CI depends on no audio hardware, interactive permission or special system setup.
- R17. The audio callback avoids allocation, locks, blocking, logging, I/O and unbounded work.
- R18. The repository records who owns implementation, auditing, review and approval, without duplicating existing rules.

### Key Flows

- F1. Supervised run
  - **Trigger:** A1 is present with the output volume low.
  - **Actors:** A1, A2
  - **Steps:** The experiment checks the output and starts, which is when macOS asks for permission. In one session it plays pass-through, then attenuation, while a known sound plays. A1 reports what is audible.
  - **Outcome:** The run stops, releases its resources and prints measurements.
  - **Covered by:** R1, R2, R3, R4, R6, R11
- F2. Recovery check
  - **Trigger:** A run ends normally, by interruption, by failure or by force.
  - **Actors:** A1, A2
  - **Steps:** The known sound plays again without Sonora. Leftover audio objects and system settings are compared with those before the run.
  - **Outcome:** Normal playback is confirmed, or the failure and a recovery procedure are documented.
  - **Covered by:** R7, R8

### Acceptance Examples

- AE1. **Covers R3, R4.** **Given** a known sound is playing, **when** the experiment switches from pass-through to attenuation, **then** A1 hears the level drop and no second, unprocessed copy.
- AE2. **Covers R2.** **Given** eqMac is the default output, **when** a normal run starts, **then** the experiment stops with a clear explanation before capturing anything.
- AE3. **Covers R7.** **Given** the experiment is running, **when** its process is killed, **then** ordinary playback is checked within the same session and the result is recorded.
- AE4. **Covers R7, R12.** **Given** permission is denied, **when** the experiment starts, **then** it does not report silence as success and it releases everything it created.
- AE5. **Covers R12.** **Given** a device type is not available, **when** the report is written, **then** that case is listed as unverified.

### Success Criteria

- The evidence supports one architecture verdict: validated, conditionally validated or not validated.
- Another person can build, run, stop and recover from the experiment using only the repository instructions.
- An independent reviewer can trace each conclusion to an observation or an authoritative source.

### Scope Boundaries

- No equalizer, filters, production DSP engine, app interface or preset changes.
- No installation of a virtual audio driver. That option is researched only.
- No merge without owner approval, and no work on the next milestone.

### Dependencies / Assumptions

- The owner is available for permission prompts, listening checks and hardware changes.
- The development Mac has no code signing identity. Assumption: macOS may attribute audio permission to the terminal instead of the experiment. The run must establish what happens.
- The available environment is macOS 27.2.1 on an Apple M3 with SDK 27.0. It cannot show compatibility with macOS 14.2.

### Sources / Research

- `Documentation/ARCHITECTURE.md`: open questions that this milestone must answer.
- macOS SDK 27.0, `CoreAudio/AudioHardwareTapping.h`: process tap creation is available from macOS 14.2.
- macOS SDK 27.0, `CoreAudio/CATapDescription.h`: mute behavior, process exclusion and device-specific taps. Tapping by bundle ID requires macOS 26.
- macOS SDK 27.0, `CoreAudio/AudioHardware.h`: private aggregate, tap list, clock and drift compensation keys.
- [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps): the permission prompt appears when recording first starts from an aggregate device that contains a tap. The page does not say what happens after denial, or how command-line tools are treated.
- [NSAudioCaptureUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription): required usage message, available from macOS 14.2.
- [Creating an Audio Server Driver Plug-in](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in): installation goes to `/Library/Audio/Plug-Ins/HAL` and requires a reboot.

---

## Planning Contract

**Product Contract preservation:** Requirements unchanged. F1 now says that macOS asks for permission when capture starts. The deferred questions are resolved in KTD6, KTD7 and U5.

### Key Technical Decisions

- KTD1. **One private aggregate device holds the tap and the chosen physical output.** The output is the main subdevice, which sets the clock, and the tap uses drift compensation. Startup reads both settings back and refuses to continue if they did not take effect. One callback receives captured audio and fills the output, so no ring buffer is needed. (session-settled: user-approved — chosen over separate capture and output devices, and over a virtual driver: least invasive option, with one I/O cycle.) Governs R1, R14.
- KTD2. **The experiment is an executable target in the root package, under `Experiments/`.** No production target depends on it. The existing CI then compiles it and runs its deterministic tests without a workflow change. A nested package would be left unchecked by CI. Governs R15, R16.
- KTD3. **The audio callback is written in C.** Swift does not guarantee that a callback avoids allocation or runtime locks. The C code receives preallocated state and uses lock-free atomics. Swift tests reach the counters through C accessor functions. Governs R17.
- KTD4. **The target output must be physical, and is named by its exact UID.** Transport type is not enough, because eqMac's device reports USB. The experiment also reads which plug-in owns the device. It refuses virtual and aggregate devices, and any owner it does not recognize as Apple's, unless A1 confirms that exact UID as physical hardware. A normal run also requires the target to be the default output. The coexistence option relaxes only that last rule, so eqMac is never a target. Governs R2.
- KTD5. **The tap is global, private, stereo, excludes Sonora and mutes only while it is read.** Startup fails if Sonora's process object is unknown, even when the lookup reports no error. A global tap also captures audio that other apps send to other outputs, and the report must say so. Governs R4, R5, R8.
- KTD6. **Captured audio is played only after self-capture is ruled out.** Silent mode is the default. Pass-through needs an explicit option and a passing self-capture check in the same session and device setup. Silent mode is also the clearest test for duplicate playback, because anything audible is then unprocessed audio. Governs R3, R4, R5.
- KTD7. **End-to-end latency is not measured in M1.** Measuring it needs a loopback device or a microphone recording, which conflicts with R10. The report lists the latency values that devices declare and labels them as estimates. Governs R13.
- KTD8. **Two independent deadlines cover startup, running and shutdown.** A thread inside the experiment is armed before any audio object exists and exits the process when time runs out. The launch script kills the process if that also fails. Startup has its own limit so that the permission prompt does not consume the run. Runs last 10 seconds by default and 10 minutes at most. Governs R6, R7.
- KTD9. **The experiment runs from a minimal, locally signed app bundle, opened through macOS.** This gives the permission its own identity instead of the terminal's. The script shows the output, forwards interruption to the experiment's own process and reads the exit reason from its output. Running the bare executable is a comparison case. Governs R6, R9, R12.
- KTD10. **The callback uses only streams that startup has identified.** An external interface can add its microphone to the aggregate. Startup finds the tap stream and the output stream, and refuses an output device that has its own inputs. The callback stops playing if the layout changes. Stereo goes to the first output pair and other channels stay silent. Interfaces with inputs therefore stay unverified in M1. Governs R1, R5.

### High-Level Technical Design

```mermaid
flowchart TB
  App[Other apps] --> Tap[Private process tap, excludes Sonora]
  App -. muted while tap is read .-> Out[Physical output]
  subgraph Agg[Private aggregate device]
    Tap --> CB[C callback: select stream, attenuate, count]
    CB --> Out
  end
  CB --> Stats[Atomic counters]
  Stats --> Report[Printed measurements]
  Script[Launch script deadline] -. kills if stuck .-> CB
```

Session order. Captured audio reaches the speakers only after the self-capture check.

```mermaid
stateDiagram-v2
  [*] --> Checking
  Checking --> Refused: output, stream or self-exclusion check fails
  Checking --> Starting: deadline armed
  Starting --> Silent
  Silent --> SelfCaptureCheck: pass-through requested
  SelfCaptureCheck --> Playing: marker not captured
  SelfCaptureCheck --> Releasing: marker captured or inconclusive
  Silent --> Releasing: time limit or interruption
  Playing --> Releasing: time limit, interruption, device change or layout fault
  Starting --> Releasing: any step fails
  Releasing --> [*]: released, state compared
  Starting --> Killed: deadline expires
  Silent --> Killed: deadline expires
  Playing --> Killed: deadline expires
  Releasing --> Killed: deadline expires
  Killed --> [*]
  Refused --> [*]
```

### Assumptions

- A private aggregate can combine a tap with the built-in output. This is the main hypothesis, and U4's first supervised run tests it.
- Ordinary playback returns when the process is killed. The SDK documents that private aggregates do not persist, but says nothing equivalent about taps.
- The tap delivers 32-bit floating-point audio. Startup refuses any other format.
- macOS may treat a rebuilt bundle as a new application. Permission cases therefore use one build.

### Sequencing

U1 and U2 need no audio hardware. U3 adds the session, and U4 adds the launcher and makes the first supervised run in silent mode. If KTD1 fails there, record the evidence and ask the owner before trying separate capture and output devices.

### Risks

| Risk | Response |
| --- | --- |
| Feedback raises the volume | KTD6, KTD10, no added gain (R3), low starting volume, short limit |
| The original stays muted | Mute only while reading, two deadlines (KTD8), forced-kill test before any pass-through |
| Permission denial looks like silence | Require captured signal from a known source before drawing any conclusion |
| eqMac affects the results | KTD4, and coexistence tested last, starting in silent mode |
| Results do not apply to macOS 14.2 | State the tested version and leave 14.2 unverified |

### Output Structure

```text
Experiments/AudioRouting/
├── README.md
├── Info.plist
├── run.sh
├── RealtimeCore/        C callback and counters
├── RoutingSupport/      options, output policy, cleanup order, measurements
└── RoutingExperiment/   Core Audio session and entry point
Tests/AudioRoutingExperimentTests/
```

---

## Implementation Units

### U1. Options, output policy and measurements

- **Goal:** Decide safely what a run may do, without touching audio hardware.
- **Requirements:** R2, R3, R6, R11, R15, R16, AE2
- **Dependencies:** None
- **Files:** `Package.swift`, `Experiments/AudioRouting/RoutingSupport/`, `Tests/AudioRoutingExperimentTests/`
- **Approach:** Define these commands and options:
  1. `list` and `snapshot`, which only read.
  2. `run`, silent by default, with an optional timed sequence: pass-through, 20 dB lower, silence, pass-through.
  3. Target UID, duration, confirmed physical UID and coexistence.

  Reuse `Decibels` from `SonoraDSP`. The summary keeps measured values apart from declared ones.
- **Patterns to follow:** Throwing initializers and typed errors in `Packages/SharedModels`.
- **Test scenarios:**
  - Defaults give silent mode for 10 seconds.
  - A duration of zero, a negative duration and one above 10 minutes are each rejected.
  - A missing target UID is rejected.
  - Covers AE2. eqMac as the default output is rejected when the target is the speakers.
  - Covers AE2. eqMac as both the default and the target is rejected.
  - Coexistence allows a different default output, but still rejects eqMac as the target.
  - A device with an unknown owner is rejected, and accepted only when that exact UID is confirmed.
  - Callbacks with only zero samples produce "inconclusive" unless a known source was captured earlier in the session.
  - Zero callbacks produce a failure, without division by zero.
  - The self-capture result is "passed" only with signal from the external source first, the marker emitted, and no marker captured.
- **Verification:** Tests pass on a machine with no audio device.

### U2. Real-time callback core

- **Goal:** Move captured audio to the output safely and count what happened.
- **Requirements:** R1, R3, R11, R17
- **Dependencies:** U1
- **Files:** `Package.swift`, `Experiments/AudioRouting/RealtimeCore/`, `Tests/AudioRoutingExperimentTests/`
- **Approach:** Follow KTD10. An atomic gain drives the timed sequence. Record callbacks, frames, input and output peaks, marker level in the capture, processing time, and separate input and output timestamp gaps. On a layout fault, output silence and set an atomic stop request. The marker is never mixed with captured audio.
- **Execution note:** Write the buffer tests first. They need only synthetic buffers.
- **Test scenarios:**
  - Pass-through returns identical samples.
  - Attenuation of 20 dB returns one tenth of each sample within tolerance.
  - Silent mode writes zeros over buffers that held old data.
  - Interleaved and separate-channel layouts give the same result.
  - A second input stream with signal is ignored.
  - A disabled stream with a null pointer and a nonzero size is not read.
  - An output with more than two channels receives stereo on the first pair and zeros elsewhere.
  - Different frame counts give silence, one counted fault and a stop request.
  - Non-finite input samples become zero and are counted.
  - An input timestamp gap adds one input discontinuity and no output discontinuity.
  - The marker is detected when present in the input, and not detected in music-like noise without it.
- **Verification:** Tests pass, and review finds no allocation, lock, system call or logging in the callback.

### U3. Audio session and cleanup

- **Goal:** Create the tap and aggregate, run the callback and release everything on every exit path that the process survives.
- **Requirements:** R1, R4, R5, R6, R7, R8, AE4
- **Dependencies:** U1, U2
- **Files:** `Experiments/AudioRouting/RoutingExperiment/`, `Experiments/AudioRouting/RoutingSupport/`, `Tests/AudioRoutingExperimentTests/`
- **Approach:**
  1. Arm the deadline.
  2. Record both default-output settings and the target's sample rate, volume, mute and buffer size.
  3. Check the output policy and obtain Sonora's process object.
  4. Create the tap and aggregate, then check formats, streams, clock and drift settings.
  5. Register the callback, watch for overloads and device changes, and start.
  6. Release in reverse order. Destruction is asynchronous, so compare the state repeatedly for a short, bounded time.
- **Test scenarios:**
  - A failure at each startup step releases only the earlier steps, in reverse order.
  - A failure during release is reported, and the remaining steps still run.
  - A state comparison names each setting that changed.
- **Verification:** The package builds and the deterministic tests pass. Hardware behavior is verified in U4 and U5.

### U4. Launcher, guide and first run

- **Goal:** Let another person run, stop and recover from the experiment safely, and test the main hypothesis.
- **Requirements:** R1, R4, R6, R7, R9, R10, AE4
- **Dependencies:** U3
- **Files:** `Experiments/AudioRouting/Info.plist`, `Experiments/AudioRouting/run.sh`, `Experiments/AudioRouting/README.md`
- **Approach:** The script builds the bundle under `.build`, signs it locally and launches it as KTD9 describes. The guide covers low volume, closing eqMac, permission, stopping, recovery and revoking permission.
- **Test scenarios:** Test expectation: none -- packaging is verified by running it from a clean build.
- **Verification:** A clean checkout reaches the permission prompt using only the guide. Ctrl-C stops the experiment itself. A short silent run ends with matching state and ordinary playback.

### U5. Supervised experiments

- **Goal:** Produce the evidence for the verdict.
- **Requirements:** R1, R4, R5, R7, R11, R12, R13, F1, F2, AE1, AE3, AE4, AE5
- **Dependencies:** U4
- **Files:** `Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md`
- **Approach:** Run the cases in order, with a quiet reference sound from another application. Record the environment, the numbers and what the owner heard. The operator restores any setting changed on purpose, and the state is compared after each case. Do not continue to E4 unless E1 to E3 pass.

| Case | Question | Evidence |
| --- | --- | --- |
| E1 Silent mode | Is the original suppressed? | The reference is audible before and after, inaudible during, and captured throughout |
| E2 Normal stop, interruption, hang and forced kill | Does playback return? | Recovery time for a continuous reference, then a successful new run. State is compared from outside |
| E3 Marker only | Does Sonora capture itself? | The reference is captured, then stopped. The owner hears the marker, and it is absent from the capture |
| E4 Pass-through, 20 dB lower, silence, pass-through | Does audible sound pass through Sonora? | One session, owner hears each change, output and input peaks match the gain, no layout faults |
| E5 Permission denied, and bare executable | Is failure visible, and who receives permission? | Observed status, capture level and prompt |
| E6 Ten minutes of playback | Is it stable? | No callback discontinuities, overloads or audible dropouts. Processing time and CPU use are recorded |
| E7 Sample-rate change, default-device change, disconnection | Does it stop safely? | Exit reason and state comparison |
| E8 Headphones, Bluetooth, external interface | Which outputs work? | E1, E3 and E4 repeated on what the owner has |
| E9 Sleep and wake | Does it recover or stop? | Exit reason and state comparison |
| E10 eqMac open | Can both run? | E1 first, then E3, then E4 at 20 dB lower only. The actual route is recorded |

- **Test scenarios:** Test expectation: none -- these are hardware experiments and must stay outside CI.
- **Verification:** Every case has a result or is marked unverified with the reason. The report states that private objects left by a killed process cannot be observed from outside.

### U6. Report, decision record and collaboration rules

- **Goal:** Turn the evidence into a reviewable decision and update the repository's rules.
- **Requirements:** R12, R13, R14, R18
- **Dependencies:** U5
- **Files:** `Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md`, `Documentation/ADR/ADR-0002-audio-routing.md`, `Documentation/ARCHITECTURE.md`, `AGENTS.md`, `CONTRIBUTING.md`, `README.md`
- **Approach:** Keep the ADR proposed until the owner accepts it. Put ownership and the review sequence in `CONTRIBUTING.md`, and link to it from `AGENTS.md`. Update statements that still describe the current milestone as M0.
- **Test scenarios:** Test expectation: none -- documentation only.
- **Verification:** Each conclusion links to an experiment or source, and no unverified case is described as working.

---

## Verification Contract

| Gate | Applies to | Done when |
| --- | --- | --- |
| `swift package resolve`, `swift build`, `swift test` | U1 to U4 | All succeed from a clean build, including the 20 existing tests |
| Existing CI workflow, unchanged | Pull request | Passes with no audio device or permission |
| Supervised experiments E1 to E10 | U5 | Each is recorded or marked unverified |
| `/sonora-review` and an independent Codex audit | Whole change | Valid blocking findings are fixed, and rejected findings have a reason |

**Architecture verdict**

- **Validated:** E1 to E7 pass on the built-in output, and E8 passes on at least one other output.
- **Conditionally validated:** E1 to E4 and E6 pass on the built-in output, but another case fails or is unverified. The report names the conditions.
- **Not validated:** any of E1 to E4 or E6 fails or is unverified.

No verdict covers macOS 14.2 without a test on that version.

**Milestone status**

- **Ready for review:** the Definition of Done is met.
- **Additional experiments required:** a case needed for the verdict can still be run.
- **Blocked:** progress needs an owner decision or something unavailable.

## Definition of Done

- U1 to U6 meet their verification conditions.
- The report gives one architecture verdict and one milestone status, using the rules above.
- Ordinary playback works after the last experiment, and the recorded settings match the starting state.
- Abandoned attempts are removed from the diff.
- The pull request is open for review and is not merged. The owner decides on acceptance.
