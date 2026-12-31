# Sonora EQ

Sonora EQ aims to be an open-source, native, system-wide equalizer for macOS.

**M2 is in progress.** A [terminal program](Apps/SonoraCLI/README.md) connects the engine
to the [bass preset](Presets/bass-boost.json) or another preset file. There is no graphical
interface yet. The engine still needs supervised audio testing.

## Vision

1. Capture system-wide audio.
2. Process it in a real-time DSP engine with configurable equalization.
3. Send the result to the selected output device.
4. Offer a polished native macOS interface.

Steps 1 and 3 worked in an experiment on one Mac, with conditions. See the
[feasibility report](Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md).

## Technology

In use: Swift 6, Swift Package Manager, XCTest and GitHub Actions.
The engine and the experiment use Core Audio. The real-time callback is written in C.

## Build and test

Requires macOS 14.2 or later and Xcode with Swift 6.0 or later.
There are no third-party dependencies.

```sh
swift package resolve
swift build
swift test
```

For help without audio, run `Apps/SonoraCLI/run.py --help`. The launcher requires Python 3.
Read the [owner guide](Apps/SonoraCLI/README.md) before starting audio. Sonora can mute the Mac.

## Documentation

- [Architecture](Documentation/ARCHITECTURE.md): modules, dependencies, limitations
- [ADR-0001](Documentation/ADR/ADR-0001-project-foundation.md): foundation decisions
- [ADR-0002](Documentation/ADR/ADR-0002-audio-routing.md): accepted audio routing design
- [Contributing](CONTRIBUTING.md): roles, branches, pull requests, standards
- [AGENTS.md](AGENTS.md): rules for coding agents

## License

[MIT](LICENSE)
