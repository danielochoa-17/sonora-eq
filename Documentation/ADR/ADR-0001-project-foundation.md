# ADR-0001: Project foundation

- Status: Proposed
- Date: 2026-12-26

## Context

Sonora EQ needs a base that is easy to build, test and extend. The architecture for
system-wide audio is not validated, so the foundation should not depend on it.

## Decisions

1. **One root Swift package with several targets.** Targets enforce module boundaries,
   and one `swift test` covers everything. Separate packages would add manifests
   without a current benefit. A target can be extracted later.
2. **Only modules with real code exist.** M0 has `SharedModels`, `SonoraDSP` and
   `PresetManager`. The others are listed in the architecture document.
3. **`SonoraDSP` contains parameter math only.** It has no filters and never touches
   sample buffers. That work belongs to a later milestone.
4. **Models are valid by construction.** Initializers throw on invalid values, and
   decoding uses the same initializers.
5. **Presets use JSON with a schema version.** Unknown versions are rejected
   explicitly instead of being partially read.
6. **macOS 14.2 deployment target and Swift tools 6.0.** This enables Swift 6 language
   mode while staying below the toolchain on the CI runner.
7. **No third-party dependencies.** CI pins the checkout action to a commit.
8. **MIT license.** It is short and permissive. The project owner should confirm it
   before outside contributions arrive.

## Consequences

- A clone builds with standard Swift commands and no setup.
- An app bundle will probably need an Xcode project or a packaging step. That decision
  is deferred until the app milestone.
- Contributors need Swift 6.0 or later.
