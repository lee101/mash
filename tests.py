"""Differential checks against noninteractive Bash with C-locale GNU tools."""

import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

from bench import CHECKOUT, TOOLS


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

    def test_sorting_and_runs(self):
        self.check_cases([
            "sort data", "sort -ur rows", "sort -r -u rows", "sort empty",
            "sort 'no newline' | tail -1", "tail -5 data | sort | head -3",
            "sort -r rows | head -4 | sort -u", "sort rows | uniq -c | sort -r",
            "uniq -u rows", "uniq -d rows", "uniq -c rows | tail -2",
            "uniq -c 'no newline'", "uniq -c empty", "uniq -c large | head -1",
            "cut -d: -f2 rows | sort | uniq -d | wc -l",
            "cat rows | uniq -c | head -1", "head -3 rows | uniq -c",
            "cat rows | uniq -d | uniq -c", "sort -u large | wc -c",
            "ls entries | sort -r | head -5", "sort data | grep absent",
            "printf '%s\\n' z a z b a | sort | uniq -c | sort -r",
            "printf '%s\\n' '' '' é 雪 'a b' | sort -u",
            "printf '%s\\n' one two two | uniq -d | grep -x two",
            "printf '%s\\n' | wc -l", "printf '%s\\n' '%s' '-n' 'a|b'",
        ])

    def test_counts_and_exact_search(self):
        self.check_cases([
            "wc -l data", "wc -w rows", "wc -c 'no newline'", "wc -l empty",
            "wc -l data && echo counted", "rg -x alpha data", "grep -xvi beta data",
            "grep -Fxn 'x.y' data", "grep -x '' data", "grep -e alpha data",
            "rg -Fx 'x.y' data", "echo abc | grep -x ab",
            "printf '%s\\n' -n x | grep -e -n",
        ])

    def test_block_counts(self):
        # Saturate SIMD lanes, then cross both vector and fread boundaries.
        for payload in [
            b"\n" * 131073,
            b"x" * 65535 + b"yz " + b"w" * 65536,
            b" \t\n\r\v\f" * 11000 + b"one\vtwo\fthree",
            b"a " * 65536,
            b"x" * 65535 + "é tea ☕\n".encode(),
            bytes(range(256)) * 513,
        ]:
            (self.cwd / "blocks").write_bytes(payload)
            self.check_cases(["wc -l blocks", "wc -w < blocks", "cat blocks | wc -c",
                              "head -200000 blocks | wc -w"])

    def test_heap_windows(self):
        rng = random.Random(42)
        items = ["", "a", "a", "z", "c", "cc", "C", "é", "aaa", "item 10"]
        rows = rng.choices(items, k=503)
        for n in (15, 16, 17, 31, 32, 33, 63, 64, 65):
            rows[n] = "é" + "a" * n
            rows[-n] = "a" * n + "é"
        (self.cwd / "unsorted").write_text("\n".join(rows), encoding="utf-8")
        self.check_cases([
            f"sort {flags} unsorted | {end} -{k}"
            for flags in ("", "-r", "-u", "-ur")
            for end in ("head", "tail")
            for k in (0, 1, 3, 32, 503, 600)
        ] + [
            "sort -r unsorted | tail -7 | head -2",
            "sort unsorted | head -70 | sort -r | tail -5",
            "sort unsorted | head -20 | uniq -c",
            "cat unsorted | sort -r | tail -3 | wc -c",
        ])

    def test_paths_and_numbering(self):
        self.check_cases([
            "basename docs/main.mojo .mojo", "basename main main", "basename ''",
            "basename ///", "basename 'dir/é.txt/' .txt", "basename /one/two///",
            "dirname /usr/bin/env bare / /tmp/ ''", "dirname a//b/c// a///b ///a",
            "dirname a/b a/c d/e | sort -u", "basename 'a/b c' | wc -w",
            "cat -n data", "cat -b data", "cat -n 'no newline' | wc -l",
            "cat data | cat -b | head -4", "tail -5 rows | cat -n | wc -c",
            "echo -n", "echo -n '' | wc -l", "echo -n word | wc -c",
            "echo -n hello; echo world", "echo -n one | sort",
        ])

    def test_readme_cookbook(self):
        shutil.copytree(MASH.parent / "examples", self.cwd / "examples")
        readme = (MASH.parent / "README.md").read_text(encoding="utf-8")
        blocks = re.findall(r"^```mash\n(.*?)^```$", readme, re.S | re.M)
        cases = [line for block in blocks for line in block.splitlines() if line.strip()]
        self.assertGreaterEqual(len(set(cases)), 72)
        self.assertEqual(len(cases), len(set(cases)))
        self.check_cases(cases)

    def test_sort_limit_fails_without_partial_output_or_replay(self):
        (self.cwd / "over-limit").write_bytes(b"\n" * 1_000_001)
        result = self.shell(MASH, "-c", "echo once; sort over-limit | head -1")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, b"once\n")
        self.assertIn(b"sort exceeds", result.stderr)

    def test_checkout(self):
        self.cwd = MASH.parent
        self.env = dict(self.env, PWD=str(self.cwd))
        self.check_cases(CHECKOUT)

    def test_tool_probes(self):
        self.assertEqual(len(TOOLS), 24)
        proc = self.shell(sys.executable, MASH.with_name("bench.py"), "--tools", "--eval")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.count(b"PASS  status="), sum(map(len, TOOLS.values())))
        # A silent zero exit must not pass the false probe.
        proc = self.shell(sys.executable, MASH.with_name("bench.py"), "--tool", "false",
                          "--eval", "--baseline", shutil.which("true"))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn(b"mismatch: false", proc.stderr)

    def test_borrowed_rows_and_batches(self):
        lines = ["aZ" * n + "é XYZ" for n in (0, 7, 16, 31, 32, 64, 32768)]
        (self.cwd / "mixed").write_text("\n".join(lines * 3), encoding="utf-8")
        self.check_cases([
            "tr a-z A-Z < mixed", "tr A-Z a-z < mixed",
            "tr a-z A-Z < mixed | tr A-Z a-z", "cut -b 1-2 mixed",
            "cut -b 100000- mixed", "cut -b 1-4,3-6 rows",
            "awk '{print NR,$2,NF}' mixed | awk '{print $2,$1}'",
            "awk -F: '{print $2,$1,NF}' rows | awk '{print NR,$NF,$3}'",
        ])
        proc = self.shell(MASH, "--native-only", "-c", "cut -b1 mixed | wc -l")
        self.assertIn(b"cannot read input", proc.stderr)

    def test_search_terms(self):
        self.check_cases([
            f"{tool} {flags} '{pattern}' data"
            for tool in ("rg", "grep -E")
            for flags in ("-n", "-ic", "-x", "-v", "-m 2", "-q")
            for pattern in ("^alpha", "beta$", "^$", "^alpha$|^ALPHA ", "alpha|beta",
                            "alpha|pha", "notfound|missing", "alpha$|^x")
        ] + [
            "grep '^a' data", "grep -n 'a$' data", "grep -e '^a' -e 'beta$' data",
            "rg -n -e alpha -e beta data", "rg -F -e x.y -e 'a|b' data",
            "rg --fixed-strings '^alpha' data", "grep --fixed-strings 'x.y' data",
            "cat data | rg -i '^a|beta$' | head -2", "rg -n '^second$' 'no newline'",
            "rg 'abc|^$' empty || echo missing", "grep -E 'x|y' data | wc -l",
            "rg -n '^$|^beta$' data && echo found", "echo 'a|b' | grep -F 'a|b'",
            r"rg -n '^x\.y$|^beta$' data", r"grep -En '^x\.y$|^beta$' data",
            r"echo 'a|b' | rg 'a\|b'", r"echo '$' | rg '^\$$'",
            r"echo '(test)' | rg '\(test\)'", r"echo 'é' | rg '^é$|test'",
        ])

    def test_after_context(self):
        self.check_cases([
            f"seq 12 | {tool} {flags} -e 2 -e 6 -e 8 {pipeline}"
            for tool in ("rg", "grep")
            for flags in ("-A 1", "-nA2", "-A3 -n", "-A20", "-nvA1")
            for pipeline in ("", "| head -3", "| wc -l")
        ] + [
            "head -6 data | grep -nA1 -e alpha -e xay",
            "rg -A1 -n first 'no newline'",
            "rg -A1 missing data || echo missing",
        ])

    def test_sed_print_lists(self):
        self.check_cases([
            "sed -n '1p;3,5p;7p' data",
            "sed -n ' 5p; 2,4p ; 3p;3p;' data",
            "sed -n '4,$p;2p' data", "sed -n '1p;3,$p' data",
            "sed -n '1,4p;2,5p' data | head -3",
            "sed -n '2p;2p;2p' 'no newline'",
            "cat data | sed -n '1,3p;3p;3p' | tail -3",
        ])

    def test_whole_expression_fallback(self):
        self.check_cases([
            "echo once && printf '%d\\n' 42",
            "echo once; echo \"$PWD\"",
            "echo once; grep '^a.*a' data",
            "grep 'alpha|beta' data", "grep -E '^(alpha|beta)' data",
            "rg -A0 alpha data", "grep -A2 -m 1 alpha data",
            r"rg '\w+' data", r"grep 'a\|b' data", "rg 'a$b' data",
            "rg -- alpha data -A3", "rg alpha data -A1 extra",
            "rg 'foo|b.ta' data", "rg -e alpha -e 'b.ta' data",
            "sed -n '1p;2d' data", "sed -n '1p;/alpha/p' data",
            "echo once; rg 'a.*a' data",
            "echo once; cat data | sort -n | head -2",
            "echo once; ls entries/item-0?",
            "echo once # comment\nprintf '%d' 1",
            "echo once; echo $(pwd)",
            "echo 'one\ntwo' | head -1", "grep -c alpha data | cat",
            "sed 's/[a-z]/X/g' data", "sed -n '/^alpha/p' data",
            "cut --complement -f1 rows", "cat data | tr -d '\\n'",
            "uniq -i rows", "tail -c 4 rows", "sed '1q' data",
            "sort -k 2 data", "wc -lw data", "printf '%s' foo",
            "basename -a dir/a dir/b", "echo -e 'a\\nb'", "cat -s data",
        ], native=False)

    def test_native_and_fallback_c_string_boundaries(self):
        for size in (7, 15, 16, 22, 23, 24, 31, 32, 63, 64, 127, 128):
            name = "x" * size
            (self.cwd / name).write_text("test\n")
            self.check_cases(["cat " + name])
            command = "printf " + name[:size - 7] if size > 7 else "echo $0"
            self.check_cases([command], native=False)

    def test_bash_lists(self):
        self.check_cases([
            "echo once # rest is a comment", "\n# prelude\n\necho one\necho two\n",
            "cat data | # stage\n grep alpha |\n wc -l", "echo hello\\\nworld",
            "echo foo \\\n  bar", "false ||\n# note\n echo recovered",
            "true &&\n echo yes; # after semicolon\n : ignored",
            "! true", "! ! true", "! false && echo yes", "! cat data | grep absent",
            "! true | grep absent && echo ok", "echo '!' && echo a#b",
            "false && echo no || :; echo yes", ": && echo ready",
        ])

    def test_predicates(self):
        self.check_cases([
            "test", "test ''", "test word", "[ ]", "[ ! -e missing ]",
            "test -e data && test -f rows", "test -d entries && echo exists",
            "[ -s empty ] || echo empty", "[ ! -s data ]", "[ -d data ]",
            "[ -n 'a b' ] && [ -z '' ]", "test -z '' && echo ok",
            "[ abc = abc ]", "[ a != b ]", "test 003 -eq +3",
            "test -1 -lt 2 && [ 5 -gt 4 ]", "test 2 -le 2 && test 4 -ge 3",
            "test 5 -ne 5 || echo equal", "test a '<' b", "! [ -f absent ]",
            "[ -f 'no newline' ] && cat 'no newline' | wc -c",
        ])

    def test_stream_input(self):
        self.check_cases([
            "wc -l < data", "wc -c <'no newline'", "< data wc -w", "cat<data",
            "head -2 < data", "tail -2 < rows | cut -d: -f1",
            "sort -u <rows", "grep -n alpha <data", "rg -F 'x.y' <data",
            "cat -n <rows | tail -1", "tr a-z A-Z < data | wc -c",
            "sed -n '1,3p' <data", "cut -d : -f2 <rows | uniq",
            "uniq -c < rows", "awk '{print NR,$1}' < data",
        ])

    def test_cli_stdin(self):
        payload = b"one:1\nthree:3\none:1\ntwo:2\n" + b"x" * 70000 + b"\nlast:4"
        for expr in [
            "cat", "cat -n | head -2", "wc -l", "wc -c", "tail -2",
            "sort | uniq -c", "tr a-z A-Z | grep ONE", "sed 's/:/ /g'",
            "cut -d : -f 2", "awk -F: 'NF>1 {print NR,$2}'", "awk '{print NR,$1}'",
            "grep -q missing", "grep -n one | wc -l", "head -0",
        ]:
            with self.subTest(expr=expr):
                def invoke(*args):
                    p = subprocess.run([*args, "-c", expr], input=payload,
                                       cwd=self.cwd, env=self.env, capture_output=True, timeout=5)
                    return p.returncode, p.stdout, p.stderr
                self.assertEqual(invoke(MASH, "--native-only"), invoke("bash", "--noprofile", "--norc"))

    def test_series_and_awk(self):
        self.check_cases([
            "seq 5", "seq 0", "seq -3 2", "seq -w 8 11", "seq -w -3 3",
            "seq 10 -2 1", "seq -w 01 2 10 | tail -3",
            "seq 1000000000 | head -3", "seq 8 | sort -r | head -4",
            "awk '{print $1,$NF}' data", "awk -F: '{print NF,$2}' rows",
            "awk -F : 'NF>=2 {print NR,$1,$NF}' rows", "awk 'NF' data",
            "cat data | awk 'NR>2 {print $0}' | head -2",
            "seq 3 | awk '{print NR,$1}'", "awk 'NF==0' data",
            "awk '{print $9}' rows", "awk '{print NR,NF}' 'no newline'",
            "seq 30 | head -18 | tail -5 | awk 'NR<=3 {print NR,$1}'",
            "seq 30 | tail -n +7 | head -5 | wc -l", "seq 30 | tail -n +42 | wc -w",
            "seq 30 | head -n 0 | wc -w", "seq 30 | tail -n 4 | wc -c",
            "seq -w -20 3 10 | tail -3 | head -2", "seq 10 | awk 'NR<1'",
        ])

    def test_large_series_windows(self):
        for expr, expected in [
            ("seq 1000000000 | tail -2", b"999999999\n1000000000\n"),
            ("seq 1000000000 | wc -l", b"1000000000\n"),
            ("seq 1000000000 | awk 'NR==3 {print $1}'", b"3\n"),
        ]:
            got = self.shell(MASH, "--native-only", "-c", expr)
            self.assertEqual((got.returncode, got.stdout), (0, expected))

    def test_unsupported_shell_shapes(self):
        for expr in [
            "test -r data", "[ 1 -eq nope ]", "[ -f missing", "[[ -s data ]]",
            "test x -o y", "seq 0.5 2", "seq -s, 4", "awk '{print $1+1}' data",
            "awk 'BEGIN {print 1}'", "cat <data <rows", "cat <<EOF\nhello\nEOF",
            "cat data | grep hello <rows", "cat <&0", "ls > file", "echo ok &&\n# missing",
        ]:
            with self.subTest(expr=expr):
                got = self.shell(MASH, "--native-only", "-c", "echo prefix; " + expr)
                self.assertEqual((got.returncode, got.stdout), (125, b""))

    def test_composed_text_stages(self):
        (self.cwd / "fixture").write_bytes(b"one:1\none:1\ntwo:2\nabc\n\n\n:abc:x\nfinal")
        rng = random.Random(26)
        stages = [
            "head -3", "head -0", "tail -4", "tail -n +2", "tail -2", "uniq",
            "cut -s -d: -f1", "cut -d: -f2-", "cut -c1-3", "tr -d a",
            "tr a-z A-Z", "sed p", "sed 2d", "sed -n 1,3p", "sed s/a/Z/g",
            "sed s/final//", "grep -Fv one", "grep -n a",
            "sort", "sort -ur", "uniq -d", "uniq -c", "uniq -u",
            "grep -x abc", "sed -n /abc/p",
            "awk 'NF'", "awk 'NR<=3 {print NR,$1}'", "awk -F: '{print $NF}'",
        ]
        cases = []
        for _ in range(500):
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
        for bad in [expr, "echo once &&", "echo once; echo '", "echo once; sort -n data"]:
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
            ("! grep absent data", 0, b"", "1"),
            ("[ -e missing ] || seq 3 | wc -l", 0, b"3\n", "0 0"),
            ("cat | head -1", 125, b"", ""),
            ("wc -l < rows", 0, b"6\n", "0"),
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
