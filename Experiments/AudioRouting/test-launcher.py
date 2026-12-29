#!/usr/bin/env python3
"""Checks run.sh with a stand-in program that uses no audio. Takes about 20 seconds.

Not part of CI, because it depends on timing.
"""
import os
import pty
import shutil
import signal
import subprocess
import tempfile
import time
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
STAND_IN = r"""
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
static volatile sig_atomic_t stop;
static void on_signal(int number) { stop = number; }
int main(int argc, char **argv) {
    int hangs = argc > 2 && !strcmp(argv[2], "hang");
    signal(SIGINT, hangs ? SIG_IGN : on_signal);
    printf("limit: %d\n", hangs ? 4 : 60);
    fflush(stdout);
    for (int i = 0; i < 300 && !stop; i++) usleep(100000);
    printf("result: failed\n");
    return 1;
}
"""


class Launcher:
    """A copy of run.sh whose build step returns the stand-in."""

    def __init__(self, root, mode):
        self.root = Path(root).resolve() / mode
        folder = self.root / "Experiments/AudioRouting"
        for path in (folder, self.root / "bin", self.root / "out"):
            path.mkdir(parents=True)
        for name in ("run.sh", "Info.plist"):
            shutil.copy(SOURCE / name, folder)
        plist = folder / "Info.plist"
        plist.write_text(plist.read_text().replace("routing-experiment", "launcher-test"))
        self.binary = self.root / "out/RoutingExperiment"
        subprocess.run(["cc", "-x", "c", "-", "-o", self.binary], input=STAND_IN, text=True, check=True)
        swift = self.root / "bin/swift"
        swift.write_text(f'#!/bin/bash\n[[ "$*" != *show-bin-path* ]] || echo "{self.binary.parent}"\n')
        swift.chmod(0o755)
        self.work = self.root / ".build/routing-experiment"
        bundled = self.work / "Sonora Routing Experiment.app/Contents/MacOS/RoutingExperiment"
        self.executable = str(self.binary if mode == "direct" else bundled)
        self.command = [str(folder / "run.sh"), *(["--direct"] if mode == "direct" else []), "run"]
        self.environment = dict(os.environ, PATH=f"{self.root / 'bin'}:{os.environ['PATH']}")

    def is_running(self):
        paths = subprocess.run(["ps", "-axo", "comm="], capture_output=True, text=True).stdout
        return self.executable in paths.splitlines()

    def wait(self, running, seconds):
        limit = time.time() + seconds
        while self.is_running() != running and time.time() < limit:
            time.sleep(0.1)
        assert self.is_running() == running, f"expected running={running}"

    def start(self, case, **options):
        process = subprocess.Popen(
            [*self.command, case], env=self.environment, start_new_session=True,
            preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL), **options)
        self.wait(True, 10)
        return process


def check_interruption(launcher):
    process = launcher.start("normal", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    second = subprocess.run([*launcher.command, "normal"], env=launcher.environment, capture_output=True, text=True)
    assert second.returncode == 1 and "Another run" in second.stderr
    process.send_signal(signal.SIGINT)
    launcher.wait(False, 5)
    assert process.wait(10) == 1


def check_closed_terminal(launcher):
    pid, terminal = pty.fork()
    if pid == 0:
        os.execve(launcher.command[0], [*launcher.command, "normal"], launcher.environment)
    launcher.wait(True, 10)
    os.close(terminal)
    launcher.wait(False, 5)
    os.waitpid(pid, 0)


def check_hang_without_terminal(launcher):
    reader, writer = os.pipe()
    process = launcher.start("hang", stdout=writer, stderr=writer)
    os.close(writer)
    os.close(reader)
    launcher.wait(False, 12)
    assert process.wait(10) != 0


with tempfile.TemporaryDirectory() as root:
    for mode in ("bundle", "direct"):
        launcher = Launcher(root, mode)
        for check in (check_interruption, check_closed_terminal, check_hang_without_terminal):
            check(launcher)
            assert not (launcher.work / "lock").exists(), "the lock was left behind"
            print(f"passed: {mode} {check.__name__}")
