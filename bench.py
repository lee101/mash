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


# Read-only inspection commands drawn from development of this checkout.
CHECKOUT = (
    "ls -a | head -40",
    "wc -l engine.mojo; head -12 engine.mojo",
    "sed -n '225,260p' README.md",
    "sed -n '24,43p;94,123p;248,280p' engine.mojo",
    "sed -n '440,467p;365,404p' engine.mojo",
    "sed -n '15,58p;185,202p' compiler.mojo | head -20",
    "sed -n '42,79p;232,255p' tests.py | wc -l",
    "rg -n 'word|COUNT' engine.mojo",
    "rg -n 'sift_down|largest|window' engine.mojo",
    "rg -n 'limit|COUNT' engine.mojo | head -26",
    "rg -n 'word|wc|UTF|sort|Previous' README.md | tail -10",
    "rg -n 'baseline|data|runs' bench.py",
    "rg -n 'wc|COUNT' compiler.mojo",
    "rg -n 'rg|wc|sed' compiler.mojo | tail -16",
    "rg -n 'glob|42|unsupported' parser.mojo",
    "rg -n 'block_counts|heap_windows' tests.py",
    "rg -n '^def |^struct ' engine.mojo | head -12",
    "rg '^from ' compiler.mojo | cut -d ' ' -f2 | sort -u",
    "rg -c '^    def test_' tests.py",
    "rg -n -e 'sort_overflow' -e 'read_error' engine.mojo",
    "grep -En '^def |^struct ' compiler.mojo",
    "grep -v '^$' counts.mojo | wc -l",
    "grep -n -e TODO -e FIXME engine.mojo || echo clean",
    "test -s README.md && rg -n '^## ' README.md | head -10",
    "tail -20 engine.mojo | grep -F return",
    "rg -n -A17 'block_counts|heap_windows' tests.py",
    "rg -nA3 'stage' engine.mojo | head -15",
    "grep -n -A 8 'test_sort_limit' tests.py",
    "rg -A2 '^def |^struct ' compiler.mojo | head -20",
    "rg -n -A3 'limit|COUNT' engine.mojo | tail -15",
    r"rg -n 'block_counts|range\(256\)|heap_windows' tests.py -A17",
    "rg -n 'sort_limit|partial_output' tests.py -A8",
    r"rg -n 'stage\.pattern|COUNT' engine.mojo -A 3 | head -15",
    r"rg -n 'runs\[' cut_ops.mojo",
    r"rg -n 'reduce_or|\.any\(' counts.mojo",
    r"grep -En 'stage\.limit|stage\.matched' engine.mojo | head -10",
)


def fixtures(root):
    entries = root / "entries"
    entries.mkdir()
    for i in range(511, -1, -1):
        (entries / f"entry-{i:03}").touch()
    with (root / "data").open("wb") as stream:
        for i in range(16384):
            tag = "needle" if i % 31 == 0 else "normal"
            stream.write(f"{i:06} {tag} {'.' * 49}\n".encode())


def benchmark(root, runs, baseline=None, cases=CASES):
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
    for expr in cases:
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
    parser.add_argument("--checkout", action="store_true", help="inspect the Mash checkout instead of generated fixtures")
    parser.add_argument("--baseline", type=Path, help="also compare a previous Mash executable")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    baseline = args.baseline.resolve() if args.baseline else None
    if args.checkout:
        benchmark(MASH.parent, args.runs, baseline, CHECKOUT)
    else:
        with tempfile.TemporaryDirectory(prefix="mash-bench-") as temp:
            fixtures(Path(temp))
            benchmark(Path(temp), args.runs, baseline)
