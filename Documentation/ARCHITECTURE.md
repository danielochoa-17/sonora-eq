# Architecture

## Current modules

One Swift package at the repository root defines every module.
Sources live in `Packages/<Module>` and tests in `Tests/<Module>Tests`.

| Module | Responsibility | Depends on |
| --- | --- | --- |
| `SharedModels` | Validated equalizer band and preset values | none |
| `SonoraDSP` | Parameter math: decibels and angular frequency | none |
| `PresetManager` | Versioned JSON encoding and decoding of presets | `SharedModels` |

```mermaid
graph TD
    PresetManager --> SharedModels
    SonoraDSP
```

## Dependency direction

- `SharedModels` depends on no other project module.
- `SonoraDSP` stays free of UI, storage and Core Audio device code.
- Lower-level modules never import the app. Cycles are not allowed.

## Planned modules

These do not exist yet. Each one is created when its first real code is written.

| Module | Intended responsibility |
| --- | --- |
| `AudioCapture` | Obtain system audio |
| `AudioRouting` | Select and manage output devices |
| `AudioEngine` | Connect capture, DSP and output |
| `AudioMonitoring` | Levels and engine health |
| `Apps/SonoraApp` | SwiftUI application |

## Unvalidated audio architecture

The design for system-wide equalization has not been validated. Core Audio Process
Taps can capture audio, but we do not assume that they provide a complete output
equalizer on their own. A prototype must answer at least these questions:

- Can the original audio be muted reliably while the processed audio plays?
- What latency and clock drift appear between capture and output?
- What happens when the output device or its sample rate changes?
- Which permissions, signing and distribution limits apply?

## Known limitations

- There is no application target and no audio functionality.
- `PresetManager` converts data only. It does not read or write files.
- Band and preamp ranges are provisional until the DSP engine exists. Narrowing them
  later would reject existing presets and needs a new schema version.
- `EqualizerBand` allows up to 20 kHz. At low sample rates that can exceed the Nyquist
  limit, which `SonoraDSP` reports when the sample rate is known.
- CI uses one macOS and Xcode version. macOS 14.2 is the declared deployment target,
  but tests do not run on it.
