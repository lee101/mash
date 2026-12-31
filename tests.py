"""Differential checks against noninteractive Bash with C-locale GNU tools."""

import os
from pathlib import Path
import random
import subprocess
import tempfile
import unittest


MASH = Path(__file__).resolve().with_name("mash")


class ShellTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="mash-tests-")
        cls.addClassCleanup(tmp.cleanup)
        cls.cwd = Path(tmp.name)
        cls.env = {
            "PATH": os.environ["PATH"],
            "LC_ALL": "C",
            "HOME": tmp.name,
            "PWD": tmp.name,
        }
        entries = cls.cwd / "entries"
        entries.mkdir()
        for name in [".hidden", "file with spaces", "A", "z", "a#b"]:
            (entries / name).touch()
        for i in range(63, -1, -1):
            (entries / f"item-{i:02}").touch()
        (cls.cwd / "data").write_bytes(
            b"alpha\nALPHA beta\n\nbeta\nx.y\nxay\n" + b"z" * 127 + b"alpha\n"
        )
        (cls.cwd / "no newline").write_bytes(b"first\nsecond")
        (cls.cwd / "empty").touch()
        (cls.cwd / "rows").write_bytes(
            b"id:x:one\nid:x:one\nid:y:two\nplain\n\n:a::\nlast:x:end"
        )
        (cls.cwd / "large").write_bytes(
            b"aa:bbb:cc\n" * 10000 + b"x" * 70000 + b"\nlast\n\n"
        )

    def shell(self, *argv):
        return subprocess.run(
            argv, cwd=self.cwd, env=self.env, stdin=subprocess.DEVNULL,
            capture_output=True, timeout=5,
        )

    def check_cases(self, cases, *, native=True):
        for expr in cases:
            with self.subTest(expr=expr):
                plan = self.shell(MASH, "--explain", "-c", expr)
                self.assertEqual(plan.returncode, 0, plan.stderr)
                self.assertEqual(plan.stdout.strip(), b"native" if native else b"bash")
                ref = self.shell("bash", "--noprofile", "--norc", "-c", expr)
                options = ["--native-only"] if native else []
                got = self.shell(MASH, *options, "-c", expr)
                self.assertEqual(
                    (got.returncode, got.stdout, got.stderr),
                    (ref.returncode, ref.stdout, ref.stderr),
                )

    def test_quotes_and_short_circuit(self):
        self.check_cases([
            "true", "false", "pwd", "echo",
            r"""echo 'two words' "" a\ b '&&' "\q" x#y""",
            "echo left' and 'right | head -1",
            "false && echo skipped || echo picked",
            "true || echo skipped && echo picked",
            "false && echo skipped && pwd; echo next",
            "echo first; false;",
            "true || cat absent",
            "echo test | grep missing || echo fallback",
            "echo test | grep missing | wc -l && echo ok",
        ])

    def test_listing_and_head(self):
        self.check_cases([
            "ls entries", "ls -a entries", "ls -A entries | head -n 7",
            "ls entries | head -20 && pwd",
            "ls entries | head -n 0",
            "ls entries | grep item | head -3 | wc -l",
        ])

    def test_file_pipelines(self):
        self.check_cases([
            "cat empty", "cat 'no newline'", "cat 'no newline' | wc -l",
            "head -n 2 'no newline'", "head -1 data", "head -n 0 data",
            "cat data | head -2 | grep alpha", "grep alpha data",
            "grep -F 'x.y' data", "grep -i alpha data | head -2",
            "grep -v beta data | wc -l", "grep -n alpha data",
            "grep notfound data", "grep nothing empty",
            "rg -F 'x.y' data", "cat data | rg alpha",
            "rg -n alpha data | head -2", "rg -i alpha data | wc -l",
            "rg -v beta data", "rg notfound data",
            "rg -c alpha data", "rg -c missing data", "grep -c missing data",
            "grep -ic alpha data", "grep -q alpha data && echo found",
            "rg -q missing data || echo missing", "cat data | grep -m 2 alpha",
            "rg -m1 beta data | wc -l", "grep -m0 -c alpha data",
            "head -n 3 data | grep -nv ALPHA | grep -n alpha",
            "grep -i alpha data | head -2 | grep -n beta | wc -l",
        ])

    def test_edits(self):
        self.check_cases([
            "sed -n '2,4p' data", "sed -n -e '3p' rows | wc -l",
            "sed '1,3d' rows", "sed '2,$d' rows", "sed 2p 'no newline'",
            "sed '1,3p' data | head -1", "head -1 rows | sed p",
            "sed 's/:/ /g' rows", "sed -e 's#id#ID#' rows | grep ID",
            "sed 's/x//g' rows | tail -2", "sed 's/end//' rows | wc -c",
            "cat rows | tr a-z A-Z | sed -n '2,4p' | cut -d: -f2",
            "cut -d: -f1,3- rows", "cut -s -d : -f 2 rows | uniq",
            "cut -b 2-5 rows | wc -c", "cat rows | cut -c1-2 | head -4",
            "cat rows | tr -d ':'", "cat rows | tr -s : | wc -w",
            "cat rows | tr '[:lower:]' '[:upper:]' | tail -n +3",
            "cat data | tr a-z A-Z | grep ALPHA | wc -c",
            "cat 'no newline' | tr -d second | wc -c",
            "sed 's/second//' 'no newline' | uniq",
            "sed 's/b/v/g' large", "cut -d: -f2- large",
            "sed -n '9998,10003p' large | tr a-z A-Z",
            "sed -n '2,5p' data | sed p | head -3",
            "sed -n '/alpha/p' data", "sed '/beta/!d' data",
            "sed '/beta/s/a/A/g' data", "sed -n '1,3!p' data",
            "cut -s -d : -f1-3 rows", "cut -d: -f7 rows",
        ])

    def test_windows(self):
        self.check_cases([
            "tail rows", "tail -0 rows", "tail -n 3 rows", "tail -n2 rows",
            "tail -n +1 rows", "tail -n +5 rows", "tail -1 empty",
            "tail -3 rows | head -2", "head -4 data | tail -2 | tail -1",
            "cat data | tail -4 | head -2 | tail -1 | wc -l",
            "tail -3 rows | grep x | tail -2 | wc -c",
            "sed -n '2,5p' rows | tail -2", "ls entries | tail -2",
            "uniq rows", "cat rows | uniq | wc -l", "cat rows | wc -w",
            "cat 'no newline' | wc -c", "grep -n x rows | wc -c",
            "tail -4 large", "tail -n 1 large", "tail -n 20000 large",
            "grep -v last large | tail -3 | head -2",
        ])

    def test_whole_expression_fallback(self):
        self.check_cases([
            "echo once && printf '%s\\n' end",
            "echo once; echo \"$PWD\"",
            "echo once; grep '^a' data",
            "echo once; rg 'a.*a' data",
            "echo once; cat data | sort | head -2",
            "echo once; ls entries/item-0?",
            "echo once # rest is a comment",
            "echo once; echo $(pwd)",
            "echo 'one\ntwo' | head -1", "grep -c alpha data | cat",
            "sed 's/[a-z]/X/g' data", "sed -n '/^alpha/p' data",
            "cut --complement -f1 rows", "cat data | tr -d '\\n'",
            "uniq -c rows", "tail -c 4 rows", "sed '1q' data",
        ], native=False)

    def test_native_and_fallback_c_string_boundaries(self):
        for size in (7, 15, 16, 22, 23, 24, 31, 32, 63, 64, 127, 128):
            name = "x" * size
            (self.cwd / name).write_text("test\n")
            self.check_cases(["cat " + name])
            command = "printf " + name[:size - 7] if size > 7 else "echo $0"
            self.check_cases([command], native=False)

    def test_composed_text_stages(self):
        (self.cwd / "fixture").write_bytes(b"one:1\none:1\ntwo:2\nabc\n\n\n:abc:x\nfinal")
        rng = random.Random(26)
        stages = [
            "head -3", "head -0", "tail -4", "tail -n +2", "tail -2", "uniq",
            "cut -s -d: -f1", "cut -d: -f2-", "cut -c1-3", "tr -d a",
            "tr a-z A-Z", "sed p", "sed 2d", "sed -n 1,3p", "sed s/a/Z/g",
            "sed s/final//", "grep -Fv one", "grep -n a",
        ]
        cases = []
        for _ in range(250):
            pipeline = " | ".join(rng.choices(stages, k=rng.randint(1, 6)))
            suffix = rng.choice(["", " | wc -w", " | wc -l", " | wc -c"])
            cases.append("cat fixture | " + pipeline + suffix)
        self.check_cases(cases)

    def test_planning_never_executes_a_prefix(self):
        expr = "echo once; echo changed >> marker"
        marker = self.cwd / "marker"
        plan = self.shell(MASH, "--explain", "-c", expr)
        self.assertEqual(plan.stdout.strip(), b"bash")
        self.assertFalse(marker.exists())
        for bad in [expr, "echo once &&", "echo once; echo '", "echo once; sort data"]:
            with self.subTest(expr=bad):
                result = self.shell(MASH, "--native-only", "-c", bad)
                self.assertEqual(result.returncode, 125, result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertFalse(marker.exists())
        got = self.shell(MASH, "-c", expr)
        self.assertEqual((got.returncode, got.stdout), (0, b"once\n"))
        self.assertEqual(marker.read_bytes(), b"changed\n")

    def test_session_protocol(self):
        for command, code, output, statuses in [
            ("grep missing data | cat | wc -l", 0, b"0\n", "1 0 0"),
            ("cat data | grep missing | rg alpha", 1, b"", "0 1 1"),
            ("false | cat && false || echo ok", 0, b"ok\n", "0"),
            ("false | grep absent && echo skipped", 1, b"", "1 1"),
            ("cat 'no newline'", 0, b"first\nsecond", "0"),
            ("echo must-not-run; printf test", 125, b"", ""),
        ]:
            with self.subTest(command=command):
                env = dict(self.env, MASH_PIPE_MARKER="__PIPE__", MASH_EXPRESSION=command)
                proc = subprocess.run([MASH, "--session-v1"], env=env, cwd=self.cwd,
                                      capture_output=True, timeout=5)
                trailer = f"\n__PIPE__{statuses}__PIPE__\n".encode() if statuses else b""
                self.assertEqual((proc.returncode, proc.stdout, proc.stderr),
                                 (code, output + trailer, b""))


if __name__ == "__main__":
    unittest.main()
