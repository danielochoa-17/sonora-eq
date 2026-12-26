# Sonora EQ

Sonora EQ aims to be an open-source, native, system-wide equalizer for macOS.

**Status: M0, project foundation.** There is no app yet, and nothing here captures,
processes or plays audio. The repository currently holds validated equalizer models,
DSP parameter math and a preset format, with tests and CI.

## Vision

1. Capture system-wide audio.
2. Process it in a real-time DSP engine with configurable equalization.
3. Send the result to the selected output device.
4. Offer a polished native macOS interface.

How to do steps 1 and 3 reliably is an open question. See
[Architecture](Documentation/ARCHITECTURE.md#unvalidated-audio-architecture).

## Technology

In use: Swift 6, Swift Package Manager, XCTest and GitHub Actions.
Planned: SwiftUI, Core Audio and Accelerate.

## Build and test

Requires macOS 14.2 or later and Xcode with Swift 6.0 or later.
There are no third-party dependencies.

```sh
swift package resolve
swift build
swift test
```

## Documentation

- [Architecture](Documentation/ARCHITECTURE.md): modules, dependencies, limitations
- [ADR-0001](Documentation/ADR/ADR-0001-project-foundation.md): foundation decisions
- [Contributing](CONTRIBUTING.md): branches, pull requests, standards
- [AGENTS.md](AGENTS.md): rules for coding agents

## License

[MIT](LICENSE)
