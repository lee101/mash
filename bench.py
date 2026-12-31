"""Warm-cache, fresh-process comparison. Includes spawn, pipes and stdout."""

import argparse
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns


MASH = Path(__file__).resolve().with_name("mash")
CASES = (
    "pwd && echo ok",
    "ls entries | head -20 && pwd",
    "cat data | grep -F needle | head -20",
    "rg -F needle data | wc -l",
    "sed -n '100,120p' data | cut -d ' ' -f2 | tr a-z A-Z | uniq",
    "sed 's/needle/match/g' data | grep -F match | wc -l",
    "tail -n 20 data | cut -d ' ' -f1",
    "cut -d ' ' -f2 data | uniq | wc -l",
    "[ -s data ] && awk 'NR<=12 {print $2}' data | sort -u",
    "seq 100000 | tail -5 | wc -l",
    "wc -l data",
    "cat data | wc -w",
    "cat data | wc -c",
    "sort data | head -10",
    "sort -r data | head -10",
    "sort data | tail -10",
)


def benchmark(root, runs, baseline=None):
    entries = root / "entries"
    entries.mkdir()
    for i in range(511, -1, -1):
        (entries / f"entry-{i:03}").touch()
    with (root / "data").open("wb") as stream:
        for i in range(16384):
            tag = "needle" if i % 31 == 0 else "normal"
            stream.write(f"{i:06} {tag} {'.' * 49}\n".encode())

    env = {"PATH": os.environ["PATH"], "LC_ALL": "C", "HOME": str(root), "PWD": str(root)}

    def invoke(argv):
        start = perf_counter_ns()
        proc = subprocess.run(
            argv, cwd=root, env=env, stdin=subprocess.DEVNULL,
            capture_output=True, timeout=10, check=True,
        )
        elapsed = perf_counter_ns() - start
        if proc.stderr:
            raise RuntimeError(f"{argv}: unexpected stderr {proc.stderr!r}")
        return proc.stdout, elapsed

    print(f"{runs} paired runs, warm cache, median process time (ms), LC_ALL=C")
    print("    Bash     Mash  Bash/Mash " + (" Previous  Prev/Mash " if baseline else "") + " command")
    for expr in CASES:
        commands = [["bash", "--noprofile", "--norc", "-c", expr]]
        for binary in ([MASH, baseline] if baseline else [MASH]):
            commands.append([binary, "--native-only", "-c", expr])
        expected = invoke(commands[0])[0]
        if not expected or any(invoke(cmd)[0] != expected for cmd in commands[1:]):
            raise RuntimeError(f"warmup output mismatch: {expr}")
        samples = [[] for _ in commands]
        for i in range(runs):
            for j in range(len(commands)):
                index = (i + j) % len(commands)
                output, elapsed = invoke(commands[index])
                if output != expected:
                    raise RuntimeError(f"output changed during benchmark: {expr}")
                samples[index].append(elapsed / 1_000_000)
        bash, mash, *old = map(median, samples)
        extra = f" {old[0]:8.3f} {old[0] / mash:9.2f}x" if old else ""
        print(f"{bash:8.3f} {mash:8.3f} {bash / mash:9.2f}x{extra}  {expr}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--baseline", type=Path, help="also compare a previous Mash executable")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory(prefix="mash-bench-") as temp:
        benchmark(Path(temp), args.runs, args.baseline.resolve() if args.baseline else None)
