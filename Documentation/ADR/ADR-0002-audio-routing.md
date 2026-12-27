# ADR-0002: Audio routing

- Status: Proposed
- Date: 2026-12-27

## Context

Sonora must sit between applications and the physical output. M1 tested whether that is possible
without installing anything. The evidence is in the
[feasibility report](../M1-AUDIO-ROUTING-FEASIBILITY.md).

## Decisions

1. **Use a private process tap and the physical output in one private aggregate device.** The
   output sets the clock. The tap excludes Sonora and mutes the original only while it is read.
2. **Play only on an output that is accepted as physical.** Devices from Apple plug-ins are
   accepted unless they report a virtual or aggregate transport. Known virtual plug-ins are always
   refused. Any other owner needs confirmation. Transport type and creator are not enough: eqMac's
   device passes both checks. No property proves that a device is physical.
3. **Never play captured audio after an unexpected change.** A new stream layout, format, rate or
   output means silence first and then a new start.
4. **Write the audio callback in C, or another language without hidden allocation or locks.**
5. **Do not install a virtual audio driver.** Reconsider only if an output that Sonora must support
   cannot work with a tap.

## Conditions

- The missing listening evidence in the report must be completed before this is accepted.
- Missing permission must be detected before the original audio is muted.
- Support for macOS 14.2, Bluetooth, HDMI and external interfaces needs its own evidence.
- Permission and routing must be tested with a real signing identity and distribution format.

## Consequences

- Users grant one permission and install no driver.
- Sonora rebuilds its audio objects when the output changes.
- Outputs that also have inputs need a reliable way to tell the tap stream from a microphone. The
  experiment refuses those devices.
- The code in `Experiments/` is evidence. Production modules may reuse ideas from it, but must not
  depend on it.
