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
)


def benchmark(root, runs):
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
    print("    Bash     Mash  Bash/Mash  command")
    for expr in CASES:
        if invoke([MASH, "--explain", "-c", expr])[0].strip() != b"native":
            raise RuntimeError(f"not a native expression: {expr}")
        commands = [["bash", "--noprofile", "--norc", "-c", expr], [MASH, "-c", expr]]
        expected = invoke(commands[0])[0]
        if not expected or invoke(commands[1])[0] != expected:
            raise RuntimeError(f"warmup output mismatch: {expr}")
        samples = [[], []]
        for i in range(runs):
            for index in ((0, 1) if i % 2 == 0 else (1, 0)):
                output, elapsed = invoke(commands[index])
                if output != expected:
                    raise RuntimeError(f"output changed during benchmark: {expr}")
                samples[index].append(elapsed / 1_000_000)
        bash, mash = map(median, samples)
        print(f"{bash:8.3f} {mash:8.3f} {bash / mash:9.2f}x  {expr}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=20)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory(prefix="mash-bench-") as temp:
        benchmark(Path(temp), args.runs)
