# Contributing

## Roles and review

| Role | Responsibility |
| --- | --- |
| Project owner | Final authority over architecture, scope, milestones and technical decisions |
| Claude | Lead implementation of approved milestones |
| Codex | Independent audit, and implementation support when asked |
| Claude reviewer | Reviews pull requests against these rules |
| ChatGPT | External advice, without authority over the repository |

A milestone goes through these steps in order: the owner approves the plan, the change is
implemented and tested, reviewers audit it, valid findings are fixed, and the owner accepts it.
No agent can accept a milestone or merge one into `main` without the owner's approval.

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

## Code rules

**Avoid repetition**

- Keep each rule, limit, constant and conversion in one place. Search for an existing
  one before writing another.
- Extract shared code when the copies must change together. Leave code separate when it
  only looks similar: a wrong abstraction costs more than a little duplication.
- Name constants that carry meaning, such as limits and sample rates.

**Keep the design simple**

- Give each type and function one clear responsibility.
- Prefer `struct`, `enum` and `let`. Use a class when identity or shared state is needed.
- Make invalid states impossible to represent. Use an enum instead of several related
  booleans or optionals.
- Pass dependencies in. Avoid singletons and global mutable state.
- Add a protocol when there are two real implementations or a test needs a substitute.
- Expose as little as possible. Use `public` only for what another module needs.
- Delete dead and commented-out code. Git keeps the history.

**Antipatterns to avoid**

- Types that do everything, or vague names such as `Manager`, `Helper` and `Utils` for
  new code without a clear responsibility.
- Boolean parameters that switch a function between two behaviors.
- Deep nesting where an early `guard` would do.
- `@unchecked Sendable` or `nonisolated(unsafe)` used to silence the compiler without a
  comment that explains why it is safe.
- Optimizing without a measurement, except for the real-time audio rules.
- Tests that check implementation details instead of behavior.

**Real-time audio thread**

- Do not allocate memory, take locks, block, log, or access files or the network.

Contributions are licensed under the [MIT License](LICENSE).
