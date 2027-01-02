# Sonora from the terminal

Audio runs require the owner at the Mac. Sonora can mute system sound. Playback, changes of
output and forced exits passed on one Mac. Calls, sleep and a denied permission are still
untested. See the [M2 report](../../Documentation/M2-AUDIO-ENGINE.md).

Use macOS with Xcode, Swift 6 and Python 3. The deployment target is macOS 14.2, which
has not been tested. From the repository root, this prints help without starting audio.

```sh
Apps/SonoraCLI/run.py --help
```

## Start with the owner present

1. Close other equalizers. Choose a physical output, set the volume low and take off headphones.
2. Run the command below. The launcher builds the executable, signs a local app in
   `.build/sonora` and opens it. Keep the terminal open.
3. Play familiar music. Allow system audio recording for Sonora if prompted. If the status
   reports silence, check playback and System Settings > Privacy & Security > Screen & System
   Audio Recording. A pause can also cause silence.

```sh
Apps/SonoraCLI/run.py --preset Presets/bass-boost.json
```

The preset has a broad 6 dB boost at 80 Hz with Q 0.7. The engine lowers the preamp for
headroom. Start with `--keep-during-calls` to keep equalizing during microphone use when
the output allows it. The setting resets on each run.

## Commands

Type one command per line. File paths are absolute or relative to the repository root.
At the prompt, spaces in paths need no quotes.

| Command | Effect |
| --- | --- |
| `preset FILE` | Load another preset. A rejected file leaves the current preset in place. |
| `off`, `on` | Compare with flat bands at the same preamp level and restore the filters. |
| `calls pause` | Step aside during microphone use and resume afterwards (default). |
| `calls keep` | Keep equalizing during microphone use on a supported output. |
| `status` | Print the current state, output, settings and playback counters. |
| `retry` | Request another attempt after failures. |
| `stop` | Release audio, print the summary and exit. |

The highest output is the largest sample that was played, where 1 is full scale. It leaves out the
final fade of a session. The limiter never lets it pass 0.99, so it shows how loud the audio was
and does not prove that it sounded clean. Limited frames count stereo frames where the limiter
reduced gain. Input and output discontinuities count breaks in the playback callback's sample
timelines. Totals span session changes. Terminal output can include device and preset names. Sonora saves no log
and never stores or sends audio.

## Stop and recovery

Control-D on an empty line, Control-C and closing the terminal also request a stop.
The launcher allows 15 seconds for shutdown, also after `stop`, before forcing exit. If the
launcher itself ends, Sonora stops. Only one run is possible at a time for each user. If sound does not return,
force quit SonoraCLI in Activity Monitor and reselect the output in Sound settings.
Stop testing and report the failure.

For the supervised watchdog check only, add `--simulate-hang` to the start command. Five
seconds after startup it asks the engine to block its control queue. The watchdog should
end the process after about ten seconds without progress. The launcher has a separate
25-second limit for this test. Expect an unsuccessful exit without a stop summary.

`python3 Apps/SonoraCLI/test-launcher.py` checks command forwarding, single instance,
interrupts, EOF, terminal closure, output that nobody reads, a suspended app and a hang. It uses
a signed stand-in without audio.
It uses real processes and timing and runs separately from `swift test`.
