# Architecture

## Current modules

One Swift package at the repository root defines every module.
Library sources live in `Packages/<Module>`. The terminal program lives in `Apps/SonoraCLI`.
Tests live under `Tests/`, including terminal tests in `AudioEngineTests`.

| Module | Responsibility | Depends on |
| --- | --- | --- |
| `SharedModels` | Validated equalizer band and preset values | none |
| `SonoraDSP` | Parameter math, filter coefficients and headroom for a preset | `SharedModels` |
| `RealtimeAudio` | C audio callback: filters, preset changes, fades and limiter. It opens no device | none |
| `AudioRouting` | Output rules, audio conditions, process taps and sessions | `RealtimeAudio` |
| `AudioEngine` | Decides when to equalize, step aside, retry or stop, and runs the session | `AudioRouting`, `RealtimeAudio`, `SharedModels`, `SonoraDSP` |
| `PresetManager` | Versioned JSON encoding and decoding of presets | `SharedModels` |
| `SonoraCLI` | Preset files, terminal commands and status | `AudioEngine`, `PresetManager`, `SharedModels`, `SonoraDSP` |

```mermaid
graph TD
    PresetManager --> SharedModels
    SonoraDSP --> SharedModels
    AudioRouting --> RealtimeAudio
    AudioEngine --> AudioRouting
    AudioEngine --> RealtimeAudio
    AudioEngine --> SonoraDSP
    AudioEngine --> SharedModels
    SonoraCLI --> AudioEngine
    SonoraCLI --> PresetManager
    SonoraCLI --> SharedModels
    SonoraCLI --> SonoraDSP
```

## Dependency direction

- `SharedModels` depends on no other project module.
- `SonoraDSP` stays free of UI, storage and Core Audio device code.
- Lower-level modules never import the app. Cycles are not allowed.

## Planned modules

These do not exist yet. Each one is created when its first real code is written.

| Module | Intended responsibility |
| --- | --- |
| `AudioMonitoring` | Levels and engine health |
| `Apps/SonoraApp` | SwiftUI application |

## Audio routing

System-wide routing is conditionally validated on one Mac. An experiment and then the engine
captured, muted, processed and played system audio without installing a driver. The design is accepted in
[ADR-0002](ADR/ADR-0002-audio-routing.md), and the evidence and its limits are in the
[feasibility report](M1-AUDIO-ROUTING-FEASIBILITY.md) and the [M2 report](M2-AUDIO-ENGINE.md).

Open questions:

- Does the design work after sleep, in a real call, and with other Bluetooth devices, HDMI,
  external interfaces and macOS 14.2?
- What is the end-to-end latency?
- What do signing and distribution change?

## Experiments

`Experiments/AudioRouting` holds the M1 and M2 experiment: `RealtimeCore`, `RoutingSupport` and
`RoutingExperiment`. It may use production modules. No production module may depend on it.

## Known limitations

- The [terminal launcher](../Apps/SonoraCLI/README.md) builds a locally signed bundle.
  The engine and launcher ran with real audio on AirPods and built-in speakers only. The
  [M2 report](M2-AUDIO-ENGINE.md) lists the cases still pending.
- `PresetManager` converts data only. It does not read or write files.
- Band and preamp ranges are provisional. Only three presets have played real audio. Narrowing them
  later would reject existing presets and needs a new schema version.
- `EqualizerBand` allows up to 20 kHz. At low sample rates that can exceed the Nyquist
  limit, which `SonoraDSP` reports when the sample rate is known.
- CI uses one macOS and Xcode version. macOS 14.2 is the declared deployment target,
  but tests do not run on it.
