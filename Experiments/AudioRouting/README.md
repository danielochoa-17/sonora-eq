# Audio routing experiment

An experiment for milestone M1. It captures system audio with a private process tap, passes it
through a callback and sends it to a physical output. It is not part of the product.

Results, conditions and untested cases are in the
[feasibility report](../../Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md).

It installs nothing, needs no administrator rights, records no audio and does not change the
default output.

## Before a run

1. Close eqMac and other equalizers.
2. Select a physical output in Sound settings.
3. Set the volume low. Take headphones off your ears for the first run.
4. Run `./Experiments/AudioRouting/run.sh list` and copy the UID of the output marked with `*`.

## Run

```sh
R=./Experiments/AudioRouting/run.sh
$R snapshot                               # print the settings a run must not change
$R run --output UID                       # capture for 10 seconds and output silence
$R run --output UID --self-capture        # check that Sonora does not capture itself
$R run --output UID --playback            # the same check, then play captured audio
```

**If you deny permission, sound is still muted during the run.**

macOS asks for permission to record system audio on the first run. The experiment prints what
to do at each step.

| Option | Effect |
| --- | --- |
| `--seconds N` | Length of a silent run, or of the playback part. Default 10, maximum 600 |
| `--confirm-physical UID` | Accept a device whose owner is unknown. Use it only for real hardware |
| `--coexistence` | Allow another default output, such as eqMac. Playback is always 20 dB lower |
| `--simulate-hang` | Block the process, to test the deadline |

`run.sh --direct run ...` runs the bare executable, to compare how macOS assigns permission.

Outputs that also have inputs, such as many USB interfaces, are refused. Their microphone could
be mistaken for the captured audio.

## Stop and recover

- Press Control-C. The experiment stops and releases its audio objects. If it does not
  stop within 15 seconds, the script kills it.
- If it hangs, an internal deadline ends it. The script has its own, longer deadline.
- If ordinary sound does not return, run `pkill -9 -x RoutingExperiment`. If that does not help,
  select another output in Sound settings and then the original one. As a last resort, restart
  the Mac.
- To remove the permission, open System Settings, Privacy & Security, and find the section for
  system audio recording.

`test-launcher.py` checks the launcher with a stand-in program and no audio. CI does not run it,
because it depends on timing.

Logs are written to `.build/routing-experiment/`, which Git ignores. They contain device names
and UIDs, so review them before sharing.
