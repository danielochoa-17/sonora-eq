#!/usr/bin/env python3
"""Build a local bundle and keep the terminal attached until Sonora exits."""

import fcntl
import os
from pathlib import Path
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


def processes():
    # Never signal a PID from an earlier run or a different checkout.
    listing = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True)
    for line in listing.splitlines():
        fields = line.split(None, 1)
        if len(fields) == 2 and fields[1] == str(EXECUTABLE):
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
        "--env", f"SONORA_ROOT={ROOT}", APP, "--args", *arguments,
    ], start_new_session=True)
    # The simulated hang has its own outer limit if the watchdog itself fails.
    deadline = time.monotonic() + 25 if "--simulate-hang" in arguments else None
    ready = stopped = False
    pending = b""
    partial = b""
    while True:
        # The first message proves the app has opened stdin. Closing it earlier can
        # strand a late launch waiting for a writer.
        inputs = [reader]
        if ready and writer is not None and not pending:
            inputs.append(0)
        readable, writable, _ = select.select(inputs, [writer] if pending else [], [], 0.2)
        if reader in readable:
            data = os.read(reader, 65536)
            ready = True
            lines = (partial + data).split(b"\n")
            partial = lines.pop()
            # open -W reports launch success even after a crash or watchdog exit.
            stopped |= "Stopped — stop requested.".encode() in lines
            try:
                os.write(1, data)
            except OSError:
                interrupted = True
        elif launcher.poll() is not None and not any(processes()):
            return 0 if stopped and launcher.returncode == 0 else 1

        if 0 in readable:
            try:
                pending = os.read(0, 4096)
            except OSError:
                interrupted = True
        if writable:
            pending = pending[os.write(writer, pending):]
        if interrupted and deadline is None:
            deadline = time.monotonic() + GRACE
        if ready and writer is not None and (interrupted or (0 in readable and not pending)):
            os.close(writer)
            writer = None
            pending = b""
            deadline = time.monotonic() + GRACE
            if interrupted:
                signal_app(signal.SIGINT)
        if deadline is not None and time.monotonic() >= deadline:
            signal_app(signal.SIGKILL)
            if launcher.poll() is None:
                launcher.kill()
                launcher.wait()
            sys.exit("Sonora did not stop in time. Forced shutdown.")


def main(arguments):
    os.chdir(ROOT)
    WORK.mkdir(parents=True, exist_ok=True)
    with (WORK / "lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("Another run is active.")
        subprocess.run(["swift", "build", "--product", "SonoraCLI"], check=True)
        output = subprocess.check_output(["swift", "build", "--show-bin-path"], text=True)
        binary = Path(output.strip()) / "SonoraCLI"
        if arguments == ["--help"] or not arguments:
            return subprocess.call([binary, *arguments])
        if any(processes()):
            sys.exit("Sonora is already running.")
        EXECUTABLE.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SOURCE / "Info.plist", APP / "Contents/Info.plist")
        shutil.copy(binary, EXECUTABLE)
        subprocess.run(["codesign", "--force", "--sign", "-", APP], check=True)
        with tempfile.TemporaryDirectory(dir=WORK) as folder:
            return supervise(arguments, Path(folder))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
