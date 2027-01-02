# Instructions for coding agents

Sonora EQ is a Swift package for a system-wide macOS equalizer. M2 includes the audio engine
and a [terminal program](Apps/SonoraCLI/README.md). It closed with a
reduced scope: the [M2 report](Documentation/M2-AUDIO-ENGINE.md) lists the audio cases still
pending.

## Commands

```sh
swift package resolve
swift build
swift test
swift test --filter PresetCodecTests   # one test class
```

## Where things are

- `Packages/<Module>`: sources. `Tests/<Module>Tests`: tests.
- `Experiments/`: evidence for decisions. Production modules must not depend on it.
- `Tools/sonora-reviewer/`: posts finished reviews on GitHub as a bot.
- `Package.swift`: every module and its dependencies.
- `Documentation/ARCHITECTURE.md`: module responsibilities, dependency direction and
  open questions. Read it before adding a file, module or dependency.
- `Documentation/ADR/`: decisions already made. Read the relevant one before changing it.
- `CONTRIBUTING.md`: roles, branch, commit, engineering and code rules. Read the code rules before
  writing Swift. They apply to agents too.

## How to work

1. Read the code and tests around the change first. Follow the patterns you find, and
   reuse existing code before adding more.
2. Make the smallest change that solves the problem. Mention unrelated issues instead
   of fixing them.
3. For a bug, find the cause and write a test that fails before the fix.
4. Update documentation in the same change when it would become false.
5. Run the build and all tests before saying the work is done.

If a routine detail is unclear, choose the simplest reversible option and say so.

## Project conventions

- Models are valid by construction. Validate in the throwing initializer, and make
  `init(from:)` call it so decoded data cannot skip validation.
- Throw typed errors that say what was wrong. Do not hide failures with `try?`, an empty
  `catch`, a force unwrap or a default value.
- State units in documentation comments: Hz, dB, linear amplitude or radians.
- Handle NaN, infinity and range limits in numeric code, and test them.
- Comments explain why. The code should already show what.

## Ask the project owner first

- Starting work from a later milestone: production audio capture or routing, sample
  processing, equalizer controls or product UI.
- Running the engine, the terminal program with audio or the audio experiment. They can mute
  the Mac, so the owner must be present.
- Merging a milestone into `main`.
- Adding a third-party dependency.
- Changing the preset file format, the deployment target, CI or the license.
- Posting a review on GitHub with `Tools/sonora-reviewer`.
- Pushing, opening a pull request or rewriting history, unless already authorized.

## Never

- Commit directly to `main`.
- Weaken, skip or delete a test to make CI pass.
- Commit credentials, personal data, machine-specific paths or build artifacts.
- Create empty modules for planned work.
- Describe the audio routing design as validated beyond what its report says. See
  `Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md`.
- Claim a result you did not observe. Report failures and skipped steps, and separate
  what you verified from what you assume.

## Maintaining this file

Add a rule when an agent makes a real mistake that the rule would prevent. Remove rules
that are obsolete or that tooling already enforces. Link to other documents instead of
copying them.
