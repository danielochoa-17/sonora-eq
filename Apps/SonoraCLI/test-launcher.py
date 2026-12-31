#!/usr/bin/env python3
"""Manual launcher checks with a signed stand-in. Requires macOS and timing, outside CI."""

import os
from pathlib import Path
import pty
import select
import shutil
import signal
import subprocess
import tempfile
import time

SOURCE = Path(__file__).resolve().parent
STAND_IN = r"""
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int hang = argc > 1 && !strcmp(argv[1], "--simulate-hang");
    const char *mode = argc > 2 ? argv[argc - 1] : "";
    signal(SIGINT, SIG_IGN);
    if (!strcmp(mode, "slow")) sleep(3);
    puts("ready");
    for (int i = 0; !strcmp(mode, "flood") && i < 20000; i++) puts("a report line");
    fflush(stdout);
    if (hang) {
        alarm(45);
        for (;;) pause();
    }
    char line[128];
    while (fgets(line, sizeof line, stdin)) {
        if (!strcmp(line, "stop\n")) break;
        puts(line);
        fflush(stdout);
    }
    puts("Stopped — stop requested.");
    return 0;
}
"""


def prepare(root):
    folder = root / "Apps/SonoraCLI"
    folder.mkdir(parents=True)
    shutil.copy(SOURCE / "run.py", folder)
    plist = (SOURCE / "Info.plist").read_text()
    (folder / "Info.plist").write_text(plist.replace("org.sonora.eq.cli", "org.sonora.eq.test"))
    subprocess.run(["cc", "-x", "c", "-", "-o", root / "SonoraCLI"],
                   input=STAND_IN, text=True, check=True)
    # The copied launcher can only build the stand-in.
    swift = root / "swift"
    swift.write_text('#!/bin/sh\nif [ "$2" = --show-bin-path ]; then pwd; fi\n')
    swift.chmod(0o755)
    os.environ["PATH"] = f"{root}:{os.environ['PATH']}"
    return str(folder / "run.py")


def wait_ready(fd):
    output = b""
    while b"ready" not in output:
        assert select.select([fd], [], [], 10)[0], output
        chunk = os.read(fd, 4096)
        assert chunk, output
        output += chunk


def running(executable):
    # The launcher finds the app in the same way, so the checks also need it to be found alive.
    listing = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True)
    fields = [line.split(None, 1) for line in listing.splitlines()]
    return [int(field[0]) for field in fields if field[1:] == [str(executable)]]


def wait_running(executable):
    for _ in range(300):
        if running(executable):
            return running(executable)[0]
        time.sleep(0.05)
    raise AssertionError("the app did not start, or ps shows it with another path")


def check_closed_terminal(command):
    pid, terminal = pty.fork()
    if pid == 0:
        os.execv(command, [command, "--preset", "test"])
    wait_ready(terminal)
    os.close(terminal)
    for _ in range(200):
        child, status = os.waitpid(pid, os.WNOHANG)
        if child:
            assert os.waitstatus_to_exitcode(status) == 0
            return
        time.sleep(0.1)
    raise AssertionError("launcher survived terminal closure")


def check_other_checkout(command, root, other):
    # Killing the launcher of another checkout frees the lock and can leave its app running.
    executable = other / ".build/sonora/Sonora.app/Contents/MacOS/SonoraCLI"
    executable.parent.mkdir(parents=True)
    shutil.copy(root / "SonoraCLI", executable)
    with subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as app:
        wait_running(executable)
        second = subprocess.run([command, "--preset", "test"], capture_output=True, timeout=35)
        assert second.returncode != 0 and b"already running" in second.stderr
        assert app.poll() is None
        app.communicate(b"stop\n", timeout=10)


def check_pipe(command, case, executable):
    arguments = [command, "--preset", case]
    if case == "hang":
        arguments.insert(1, "--simulate-hang")
    with subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        app = wait_running(executable)
        if case != "slow":
            wait_ready(process.stdout.fileno())
        if case == "interrupt":
            second = subprocess.run(arguments, capture_output=True)
            assert second.returncode != 0 and b"Another run" in second.stderr
            process.send_signal(signal.SIGINT)
        elif case in ("slow", "flood"):
            # Before the first report, and while nobody reads the output.
            time.sleep(1)
            process.send_signal(signal.SIGINT)
        elif case == "suspended":
            os.kill(app, signal.SIGSTOP)
            process.stdin.write(b"stop\n")
            process.stdin.flush()
        elif case == "commands":
            process.stdin.write(b"status\nstop\n")
            process.stdin.flush()
        elif case == "eof":
            process.stdin.close()
        code = process.wait(timeout=35)
        assert code == (1 if case in ("hang", "suspended") else 0)
        if case == "commands":
            assert b"status" in process.stdout.read()


with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary).resolve()
    command = prepare(root)
    executable = root / ".build/sonora/Sonora.app/Contents/MacOS/SonoraCLI"
    cases = ("commands", "eof", "interrupt", "terminal", "slow", "flood", "suspended", "hang",
             "other")
    for case in cases:
        if case == "terminal":
            check_closed_terminal(command)
        elif case == "other":
            check_other_checkout(command, root, root / "other")
        else:
            check_pipe(command, case, executable)
        assert not running(executable)
        print(f"Passed {case}", flush=True)
