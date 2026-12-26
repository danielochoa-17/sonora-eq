# Instructions for coding agents

Read `Documentation/ARCHITECTURE.md` and `CONTRIBUTING.md` before changing code.
The standards in `CONTRIBUTING.md` apply to agents too.

## Scope

The current milestone is M0, project foundation. Do not add audio capture, Process
Taps, aggregate devices, sample processing, audio routing, equalizer controls or
product UI until the project owner opens a milestone for them.

Do not create empty modules for planned work.

## Rules

- Follow the dependency direction in `Documentation/ARCHITECTURE.md`.
- Do not present the system-wide audio design as validated. It is not.
- Do not make unrelated changes.
- Update the documentation in the same change when behavior or structure changes.

## Git

- Work on a branch, never directly on `main`.
- Push, open pull requests or rewrite history only with explicit authorization.
- Do not commit build artifacts, credentials or machine-specific paths.

## Before reporting completion

Run these and report the real results, including failures and skipped steps:

```sh
swift package resolve
swift build
swift test
```

Separate what you verified from what you assume.
