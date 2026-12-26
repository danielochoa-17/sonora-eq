# Contributing

## Workflow

1. Branch from `main`. Use `feature/`, `fix/`, `docs/` or `chore/` plus a short name.
2. Keep the change focused on the current milestone.
3. Run `swift build` and `swift test`.
4. Open a pull request to `main`. Say what changed, why, and how you tested it.

Claude Code users can run `/sonora-review` for a local review of the current branch, or
`/sonora-review 12` for pull request 12. It only reports findings and does not replace
human review.

Do not commit directly to `main`. CI must pass before merging.
Write commit subjects as `type: summary`, for example `fix: reject blank preset names`.

## Engineering standards

- Prefer simple code. Add an abstraction or module when real code needs it.
- Validate input where a value is created, and throw typed errors.
- Never silence an error or weaken a test to make CI pass.
- Test behavior, including invalid input. Keep tests deterministic: no clock,
  network, audio hardware or unseeded randomness.
- Justify any new third-party dependency in an ADR.
- Record decisions with long-term impact in `Documentation/ADR/`, numbered in order.

Contributions are licensed under the [MIT License](LICENSE).
