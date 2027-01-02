# ADR-0002: Audio routing

- Status: Accepted by the project owner on 2026-12-31
- Date: 2026-12-27

## Context

Sonora must sit between applications and the physical output. M1 tested whether that is possible
without installing anything. The evidence is in the
[feasibility report](../M1-AUDIO-ROUTING-FEASIBILITY.md). M2 repeated it with AirPods and without
permission. See the [proof results](../M2-AUDIO-ENGINE.md).

## Decisions

1. **Use a private process tap and the physical output in one private aggregate device.** The
   output sets the clock. The tap excludes Sonora and does not mute. Decision 3 explains how the
   original is muted.
2. **Play only on an output that is accepted as physical.** Devices from Apple plug-ins are
   accepted unless they report a virtual or aggregate transport. Known virtual plug-ins are always
   refused. Any other owner needs confirmation. Transport type and creator are not enough: eqMac's
   device passes both checks. No property proves that a device is physical.
3. **Confirm capture before muting.** A session that does not mute confirms that sound arrives and
   keeps running. A second private tap and aggregate device then mute the original, only while
   that tap is read. Sonora plays only while that second device keeps running. If it stops, or captures no sound within two
   seconds, Sonora goes silent.
4. **Never play captured audio after an unexpected change.** A new stream layout, format, rate or
   output means silence first and then a new start.
5. **Write the audio callback in C, or another language without hidden allocation or locks.**
6. **Do not install a virtual audio driver.** Reconsider only if an output that Sonora must support
   cannot work with a tap.

## Conditions

- The second device must be tested on wired headphones. It has run on one pair of AirPods and on
  the built-in speakers. If it fails there, use one muting session after the confirming one, which
  worked on all three outputs.
- Sleep and wake, and a real call, were to pass before M2 closed. On 2027-01-01 the owner accepted
  closing M2 without them. They are still pending, as the [M2 report](../M2-AUDIO-ENGINE.md) says.
- Callbacks that stop must release the session. In one proof they stopped for about 17 s while the
  original was muted.
- Support for macOS 14.2, HDMI, external interfaces and other Bluetooth devices needs its own
  evidence.
- Permission and routing must be tested with a real signing identity and distribution format.

## Consequences

- Users grant one permission and install no driver.
- Sonora rebuilds its audio objects when the output changes.
- Outputs that also have inputs need a reliable way to tell the tap stream from a microphone. The
  experiment refuses those devices by default. Its option to accept them is not proven.
- The code in `Experiments/` is evidence. Production modules may reuse ideas from it, but must not
  depend on it.
