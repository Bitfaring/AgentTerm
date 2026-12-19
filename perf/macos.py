#!/usr/bin/env python3
"""Measures the release macOS app against perf/budgets.toml (docs/DESIGN.md section 12).

    scripts/build-macos.sh && perf/macos.py [--only name,name] [--keep]

The app is started with AGENTTERM_PERF=1 and driven through its measurement hooks (Perf.swift):
windows, tabs and keys are commands on its standard input, so nothing is typed through the
keyboard or an input method. Output goes to the shell's terminal device from outside, as
`cat file > /dev/ttysNNN` would. The shell is zsh with an empty ZDOTDIR, so the owner's startup
files are not part of the figures. Memory is phys_footprint and wake-ups are the process's own,
both from proc_pid_rusage (the figure `footprint` and `top` show).

Windows open on the screen while it runs (about two minutes): typing into them meanwhile spoils
the key figures. Exits 1 when a figure is over its budget.
"""

import argparse
import ctypes
import os
import queue
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_BINARY = ROOT / "apps/macos/build/AgentTerm.app/Contents/MacOS/AgentTerm"
BUDGETS = ROOT / "perf/budgets.toml"
MIB = 1024 * 1024
# Long enough for a session to be idle and compress its scrollback (at-session: 3 s).
SETTLE_SECONDS = 5.0
RUSAGE_INFO_V2 = 2
# The window Terminal.app's throughput was measured at.
THROUGHPUT_COLUMNS = 120
# The first launch after a build is cold (the system checks and caches the new binary) and the
# budget is for warm launches: it is run once and not counted.
LAUNCH_RUNS = 9
THROUGHPUT_RUNS = 3
KEY_PRESSES = 60
KEY_INTERVAL_SECONDS = 0.1
WAKEUP_SECONDS = 10.0
HIDDEN_TABS = 5


def read_budgets(section):
    budgets, current = {}, None
    for line in BUDGETS.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        header = re.fullmatch(r"\[(\w+)\]", line)
        if header:
            current = header.group(1)
        elif current == section:
            name, value = (part.strip() for part in line.split("=", 1))
            budgets[name] = float(value)
    return budgets


class RusageInfoV2(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64)
        for name in (
            "user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size resident_size "
            "phys_footprint proc_start_abstime proc_exit_abstime child_user_time child_system_time "
            "child_pkg_idle_wkups child_interrupt_wkups child_pageins child_elapsed_abstime "
            "diskio_bytesread diskio_byteswritten"
        ).split()
    ]


libproc = ctypes.CDLL("/usr/lib/libproc.dylib")


def rusage(pid):
    info = RusageInfoV2()
    if libproc.proc_pid_rusage(pid, RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        raise OSError(f"proc_pid_rusage failed for pid {pid}")
    return info


def footprint_mib(pid):
    return rusage(pid).phys_footprint / MIB


def write_workload(path, lines):
    """The workload Terminal.app was measured with (MEASUREMENTS.md): at-bench's mix of plain,
    coloured, Vietnamese and wide-character lines; 100,000 lines are 15.4 MiB."""
    subprocess.run(["cargo", "build", "-q", "--release", "-p", "at-bench"], cwd=ROOT / "core", check=True)
    subprocess.run([str(ROOT / "core/target/release/at-bench"), "gen", str(lines), path], check=True)


class App:
    def __init__(self, zdotdir, scrollback_mb=None):
        env = dict(os.environ, AGENTTERM_PERF="1", SHELL="/bin/zsh", ZDOTDIR=zdotdir)
        args = [str(APP_BINARY), "-fontName", "", "-fontSize", "12", "-appearance", "dark"]
        if scrollback_mb:
            args += ["-scrollbackMegabytes", str(scrollback_mb)]
        self.started = time.time()
        self.process = subprocess.Popen(
            args, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
        )
        self.lines = queue.Queue()
        self.held = []
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.process.stdout:
            self.lines.put(line.strip())

    @property
    def pid(self):
        return self.process.pid

    def send(self, command):
        self.process.stdin.write(command + "\n")
        self.process.stdin.flush()
        self.expect(f"ok {command}")

    def expect(self, prefix, timeout=10.0):
        for index, line in enumerate(self.held):
            if line.startswith(prefix):
                return self.held.pop(index)
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                line = self.lines.get(timeout=max(0.01, deadline - time.time()))
            except queue.Empty:
                break
            if line.startswith(prefix):
                return line
            if line.startswith("error"):
                raise RuntimeError(line)
            # Reports that come in another order than asked for wait to be asked for.
            if line.startswith(("first-frame", "window-visible")):
                self.held.append(line)
        raise TimeoutError(f"no '{prefix}' from the app within {timeout} s")

    def shells(self):
        result = subprocess.run(["pgrep", "-P", str(self.pid)], capture_output=True, text=True)
        return sorted(int(pid) for pid in result.stdout.split())

    def newest_tty(self, count=None, timeout=10.0):
        """The terminal device of the newest shell, once there are `count` shells."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            shells = self.shells()
            if shells and (count is None or len(shells) >= count):
                tty = subprocess.run(["ps", "-o", "tty=", "-p", str(shells[-1])], capture_output=True, text=True)
                name = tty.stdout.strip()
                if name and name != "??":
                    return "/dev/" + name
            time.sleep(0.05)
        raise TimeoutError("the shell did not start")

    def open_tab(self, command="tab"):
        before = len(self.shells())
        self.send(command)
        return self.newest_tty(count=before + 1)

    def close_newest(self):
        before = len(self.shells())
        self.send("close")
        deadline = time.time() + 10
        while len(self.shells()) >= before and time.time() < deadline:
            time.sleep(0.05)

    def quit(self):
        try:
            self.process.stdin.write("quit\n")
            self.process.stdin.flush()
            self.process.wait(timeout=10)
        except (BrokenPipeError, subprocess.TimeoutExpired):
            self.process.kill()
            self.process.wait()


def write_to_tty(tty, path):
    with open(path, "rb") as source, open(tty, "wb", buffering=0) as target:
        started = time.perf_counter()
        shutil.copyfileobj(source, target, 1 << 16)
        return time.perf_counter() - started


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(fraction * (len(ordered) - 1))))]


def measure_launch(zdotdir, results):
    runs = []
    for run in range(LAUNCH_RUNS + 1):
        app = App(zdotdir)
        try:
            # The prompt is on screen once its frame is presented and the window is shown, which
            # the window server reports after the first frame may already be drawn.
            framed = float(app.expect("first-frame", timeout=20).split()[1])
            visible = float(app.expect("window-visible", timeout=20).split()[1])
            if run > 0:
                runs.append((max(framed, visible) - app.started) * 1000)
        finally:
            app.quit()
        time.sleep(0.5)
    results["launch_ms"] = (statistics.median(runs), f"median of {LAUNCH_RUNS}: " + ", ".join(f"{r:.0f}" for r in runs))


def measure_session(zdotdir, data, results, only):
    app = App(zdotdir)
    try:
        app.expect("first-frame")
        tty = app.newest_tty()
        time.sleep(SETTLE_SECONDS)

        if "idle_wakeups_per_second" in only:
            start = rusage(app.pid)
            time.sleep(WAKEUP_SECONDS)
            end = rusage(app.pid)
            wakeups = (end.pkg_idle_wkups - start.pkg_idle_wkups) + (end.interrupt_wkups - start.interrupt_wkups)
            results["idle_wakeups_per_second"] = (wakeups / WAKEUP_SECONDS, f"{wakeups} in {WAKEUP_SECONDS:.0f} s")

        if "key_present_p99_ms" in only or "key_app_share_p99_ms" in only:
            totals, shares, echoes = [], [], []
            inactive = 0
            for _ in range(KEY_PRESSES):
                app.send("key")
                try:
                    _, total, share, echo, active = app.expect("key", timeout=2).split()
                    inactive += active == "0"
                    totals.append(float(total))
                    shares.append(float(share))
                    echoes.append(float(echo))
                except TimeoutError:
                    pass
                time.sleep(KEY_INTERVAL_SECONDS)
            if not totals:
                raise RuntimeError("no key was echoed: is an input method holding the digit?")
            note = (
                f"{len(totals)} of {KEY_PRESSES} keys; median {statistics.median(totals):.2f} ms, of which the"
                f" shell's echo {statistics.median(echoes):.2f} ms (p99 {percentile(echoes, 0.99):.2f})"
                + (f"; {inactive} while the app was not active" if inactive else "")
            )
            results["key_present_p99_ms"] = (percentile(totals, 0.99), note)
            results["key_app_share_p99_ms"] = (
                percentile(shares, 0.99),
                f"median {statistics.median(shares):.2f} ms",
            )

        if "window_mib" in only or "window_kept_after_close_mib" in only:
            time.sleep(SETTLE_SECONDS)
            base = footprint_mib(app.pid)
            app.open_tab("window")
            time.sleep(SETTLE_SECONDS)
            opened = footprint_mib(app.pid)
            app.close_newest()
            time.sleep(SETTLE_SECONDS)
            closed = footprint_mib(app.pid)
            results["window_mib"] = (opened - base, f"{base:.1f} -> {opened:.1f} MiB")
            results["window_kept_after_close_mib"] = (closed - base, f"{opened:.1f} -> {closed:.1f} MiB")

        if "hidden_tab_mib" in only:
            time.sleep(SETTLE_SECONDS)
            base = footprint_mib(app.pid)
            for _ in range(HIDDEN_TABS):
                app.open_tab()
                time.sleep(0.5)
            time.sleep(SETTLE_SECONDS)
            grown = footprint_mib(app.pid)
            for _ in range(HIDDEN_TABS):
                app.close_newest()
            time.sleep(SETTLE_SECONDS)
            results["hidden_tab_mib"] = ((grown - base) / HIDDEN_TABS, f"{HIDDEN_TABS} tabs: +{grown - base:.1f} MiB")

        if "idle_10k_mib" in only:
            tab_tty = app.open_tab()
            time.sleep(SETTLE_SECONDS)
            base = footprint_mib(app.pid)
            write_to_tty(tab_tty, data["10k"])
            time.sleep(SETTLE_SECONDS)
            idle = footprint_mib(app.pid)
            results["idle_10k_mib"] = (idle - base, f"{base:.1f} -> {idle:.1f} MiB")
            app.close_newest()
            time.sleep(1)

        if "cat_100k_seconds" in only:
            app.send(f"size {THROUGHPUT_COLUMNS} 24")
            runs = []
            for _ in range(THROUGHPUT_RUNS):
                tab_tty = app.open_tab()
                time.sleep(1)
                runs.append(write_to_tty(tab_tty, data["100k"]))
                time.sleep(2)
                app.close_newest()
                time.sleep(1)
            results["cat_100k_seconds"] = (statistics.median(runs), ", ".join(f"{r:.3f}" for r in runs))

        if "tabs_200_growth_percent" in only:
            def cycle(count):
                for _ in range(count):
                    app.open_tab()
                for _ in range(count):
                    app.close_newest()

            cycle(20)
            time.sleep(SETTLE_SECONDS)
            after_20 = footprint_mib(app.pid)
            for _ in range(9):
                cycle(20)
            time.sleep(SETTLE_SECONDS)
            after_200 = footprint_mib(app.pid)
            growth = (after_200 - after_20) / after_20 * 100
            results["tabs_200_growth_percent"] = (growth, f"{after_20:.1f} -> {after_200:.1f} MiB")
        del tty
    finally:
        app.quit()


def measure_long_scrollback(zdotdir, data, results):
    # As Terminal.app keeps every line by default, this one runs with the scrollback not limited.
    app = App(zdotdir, scrollback_mb=4000)
    try:
        app.expect("first-frame")
        tty = app.newest_tty()
        time.sleep(SETTLE_SECONDS)
        base = footprint_mib(app.pid)
        write_to_tty(tty, data["100k"])
        time.sleep(SETTLE_SECONDS + 3)
        idle = footprint_mib(app.pid)
        results["idle_100k_mib"] = (idle - base, f"{base:.1f} -> {idle:.1f} MiB")
    finally:
        app.quit()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--only", help="comma-separated budget names to measure")
    parser.add_argument("--keep", action="store_true", help="keep the temporary folder")
    options = parser.parse_args()

    budgets = read_budgets("macos")
    only = set(options.only.split(",")) if options.only else set(budgets)
    unknown = only - set(budgets)
    if unknown:
        parser.error(f"unknown budgets: {', '.join(sorted(unknown))}")
    if not APP_BINARY.exists():
        sys.exit(f"{APP_BINARY} is missing: run scripts/build-macos.sh first")

    workdir = tempfile.mkdtemp(prefix="agentterm-perf-")
    zdotdir = os.path.join(workdir, "zdotdir")
    os.mkdir(zdotdir)
    data = {"10k": os.path.join(workdir, "10k.txt"), "100k": os.path.join(workdir, "100k.txt")}
    write_workload(data["10k"], 10_000)
    write_workload(data["100k"], 100_000)

    results = {}
    try:
        if "launch_ms" in only:
            measure_launch(zdotdir, results)
        if only - {"launch_ms", "idle_100k_mib"}:
            measure_session(zdotdir, data, results, only)
        if "idle_100k_mib" in only:
            measure_long_scrollback(zdotdir, data, results)
    finally:
        if not options.keep:
            shutil.rmtree(workdir, ignore_errors=True)

    failed = 0
    print(f"{'budget':<30} {'measured':>10} {'budget':>10}  result  notes")
    for name in budgets:
        if name not in results:
            continue
        value, note = results[name]
        within = value <= budgets[name]
        failed += not within
        print(f"{name:<30} {value:>10.3f} {budgets[name]:>10.3f}  {'ok' if within else 'OVER':<6}  {note}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
