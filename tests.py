"""Differential checks against noninteractive Bash with C-locale GNU tools."""

import os
from pathlib import Path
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
        ], native=False)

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


if __name__ == "__main__":
    unittest.main()
