#!/usr/bin/env python3
"""Build a local bundle and keep the terminal attached until Sonora exits."""

import fcntl
import math
import os
from pathlib import Path
import plistlib
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parent.parent
WORK = ROOT / ".build/sonora"
APP = WORK / "Sonora.app"
EXECUTABLE = APP / "Contents/MacOS/SonoraCLI"
GRACE = 15  # Longer than the engine watchdog, in seconds.
LATE_LAUNCH = 3  # Seconds.
PRINT_LIMIT = 1 << 20  # Bytes that wait for the terminal.


def processes(suffix=""):
    # Never signal a PID from an earlier run or a different checkout. Only the check before a start
    # looks for the bundle of any checkout, by the end of its path.
    listing = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True)
    for line in listing.splitlines():
        fields = line.split(None, 1)
        if len(fields) == 2 and (fields[1] == str(EXECUTABLE)
                                 or suffix and fields[1].endswith(suffix)):
            yield int(fields[0])


def signal_app(number):
    for pid in processes():
        try:
            os.kill(pid, number)
        except ProcessLookupError:
            continue  # It stopped between ps and kill.


def supervise(arguments, folder):
    commands, reports = folder / "commands", folder / "reports"
    for pipe in (commands, reports):
        os.mkfifo(pipe, 0o600)
    # Open both ends so Launch Services can connect them in either order. No log on disk.
    writer = os.open(commands, os.O_RDWR | os.O_NONBLOCK)
    reader = os.open(reports, os.O_RDWR | os.O_NONBLOCK)
    interrupted = False

    def interrupt(number, frame):
        nonlocal interrupted
        interrupted = True

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, interrupt)
    launcher = subprocess.Popen([
        "open", "-n", "-W", "--stdin", commands, "--stdout", reports, "--stderr", reports,
        "--env", f"SONORA_ROOT={ROOT}", "--env", f"SONORA_LAUNCHER={os.getpid()}",
        APP, "--args", *arguments,
    ], start_new_session=True)
    # The simulated hang has its own outer limit if the watchdog itself fails.
    deadline = time.monotonic() + 25 if "--simulate-hang" in arguments else math.inf
    ready = stopped = signaled = False
    pending = b""  # Commands for the app.
    typed = b""  # The unfinished line of the owner.
    partial = b""  # The unfinished line of the app.
    unprinted = b""
    while True:
        # The first message proves the app has opened stdin. Closing it earlier can
        # strand a late launch waiting for a writer.
        inputs = [reader]
        if ready and writer is not None and not pending:
            inputs.append(0)
        outputs = ([writer] if pending else []) + ([1] if unprinted else [])
        readable, writable, _ = select.select(inputs, outputs, [], 0.2)
        if 1 in writable:
            try:
                # A writable pipe takes this much without blocking.
                unprinted = unprinted[os.write(1, unprinted[:select.PIPE_BUF]):]
            except OSError:
                interrupted = True
                unprinted = b""
        if reader in readable:
            data = os.read(reader, 65536)
            ready = True
            lines = (partial + data).split(b"\n")
            partial = lines.pop()
            # Only these words prove a normal stop. open -W succeeds even after a crash, and fails
            # if the app ends before it starts to wait.
            stopped |= "Stopped — stop requested.".encode() in lines
            # A terminal that stops reading must block neither the app nor this loop.
            unprinted = (unprinted + data)[:PRINT_LIMIT]
        elif launcher.poll() is not None and not any(processes()):
            # Its last words can arrive after the wait above.
            if 1 not in writable and not select.select([reader], [], [], 0)[0]:
                return 0 if stopped else 1

        ended = False
        if 0 in readable:
            try:
                pending = os.read(0, 4096)
            except OSError:
                interrupted = True
            ended = not pending
            lines = (typed + pending).split(b"\n")
            typed = lines.pop()
            if any(line.strip() == b"stop" for line in lines):
                deadline = min(deadline, time.monotonic() + GRACE)
        if writer in writable:
            pending = pending[os.write(writer, pending):]
        if interrupted:
            deadline = min(deadline, time.monotonic() + GRACE)
        if ready and writer is not None and (interrupted or ended):
            os.close(writer)
            writer = None
            pending = b""
            deadline = min(deadline, time.monotonic() + GRACE)
        if ready and interrupted and not signaled:
            signaled = True
            signal_app(signal.SIGINT)
        if time.monotonic() >= deadline:
            if launcher.poll() is None:
                launcher.kill()
                launcher.wait()
            force_exit()
            sys.exit("Sonora did not stop in time. Forced shutdown.")


def force_exit():
    # Launch Services can still start the app after open ends, so watch for a while.
    quiet_since = time.monotonic()
    while time.monotonic() - quiet_since < LATE_LAUNCH:
        if any(processes()):
            signal_app(signal.SIGKILL)
            quiet_since = time.monotonic()
        time.sleep(0.1)


def main(arguments):
    os.chdir(ROOT)
    WORK.mkdir(parents=True, exist_ok=True)
    # Shared by every checkout, because two equalizers would both change the system audio.
    identifier = plistlib.loads((SOURCE / "Info.plist").read_bytes())["CFBundleIdentifier"]
    caches = Path.home() / "Library/Caches"
    with (caches / f"{identifier}.lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("Another run is active.")
        subprocess.run(["swift", "build", "--product", "SonoraCLI"], check=True)
        output = subprocess.check_output(["swift", "build", "--show-bin-path"], text=True)
        binary = Path(output.strip()) / "SonoraCLI"
        if arguments == ["--help"] or not arguments:
            return subprocess.call([binary, *arguments])
        if any(processes(f"/{EXECUTABLE.relative_to(ROOT)}")):
            sys.exit("Sonora is already running.")
        EXECUTABLE.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SOURCE / "Info.plist", APP / "Contents/Info.plist")
        shutil.copy(binary, EXECUTABLE)
        subprocess.run(["codesign", "--force", "--sign", "-", APP], check=True)
        with tempfile.TemporaryDirectory(dir=WORK) as folder:
            return supervise(arguments, Path(folder))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
