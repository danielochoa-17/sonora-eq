# Audio routing experiment

An experiment for milestones M1 and M2. It captures system audio with a private process tap, passes it
through a callback and sends it to a physical output. It is not part of the product.

Results, conditions and untested cases of M1 are in the
[feasibility report](../../Documentation/M1-AUDIO-ROUTING-FEASIBILITY.md). Those of M2 are in the
[proof results](../../Documentation/M2-AUDIO-ENGINE.md).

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
$R snapshot                               # print settings, devices and processes that use audio
$R run --output UID                       # capture for 10 seconds and output silence
$R run --output UID --self-capture        # check that Sonora does not capture itself
$R run --output UID --playback            # the same check, then play captured audio
```

**If you deny permission, sound is still muted during the runs above.** The programs below first
confirm that they capture sound, without muting anything.

```sh
$R run --output UID --unmuted             # capture without muting, and output silence
$R run --output UID --confirm-then-mute   # confirm, then rebuild with a muting tap and play
$R run --output UID --live-mute           # confirm, then make the same tap mute, and play
$R run --output UID --second-tap          # confirm, then mute with a second tap in silence
$R run --output UID --second-tap --play   # the same, and play while the second tap mutes
$R run --output UID --second-tap --play-early   # the same, but start to play sooner
$R run --output UID --rebuild 10          # confirm, then open 10 muting sessions in turn
```

All of them except `--unmuted` and `--second-tap` alone play without the marker check, so run `--playback` on the same output first. They
play at half amplitude, about 6 dB lower. If Sonora captured itself, the repeated copies could
not add up to more than the original level.

`--second-tap` keeps the first session running and only adds a second one that mutes. It asks
whether that shortens the gap. With `--play-early` it did on one pair of AirPods. Run it without `--play` first: the first
session must keep capturing sound while the second one mutes. Use continuous sound, because one
second without it ends the run.

`--play` waits until the second tap captures sound. `--play-early` waits only for its first
callback, so the original could still be audible for a moment and sound doubled. The run ends if
the second tap captures no sound in two seconds.

`--rebuild` follows the default output. The original returns for two seconds between sessions.
If the Mac sleeps during this run, wake it within a minute, because the launch script counts that
time. A change in the settings is printed but does not fail this run.

`snapshot` can run in another terminal during a run. It prints the names of apps that use audio,
so review it before sharing.

macOS asks for permission to record system audio on the first run. The experiment prints what
to do at each step.

| Option | Effect |
| --- | --- |
| `--seconds N` | Length of a silent run, of the playback part, or of each muting session. Default 10, maximum 600 |
| `--confirm-physical UID` | Accept a device whose owner is unknown. Use it only for real hardware |
| `--coexistence` | Allow another default output, such as eqMac. Playback is always 20 dB lower |
| `--zero-input` | Ask for zero input channels from an output that has inputs. See below |
| `--check-permission` | With `--unmuted`, write the tap's settings back and print the status |
| `--simulate-hang` | Block the process, to test the deadline |

`run.sh --direct run ...` runs the bare executable, to compare how macOS assigns permission.

Outputs that also have inputs, such as many USB interfaces, are refused. Their microphone could
be mistaken for the captured audio.

`--zero-input` accepts such an output only if the private device reports zero input channels for
it and has a single stereo input, which must be the tap. This is not proven on hardware. Start
with `--unmuted`, stop all sound and speak: the input peak must stay at zero.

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
