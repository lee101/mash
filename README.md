# Mash

**Run a Bash pipeline in one process.** Mash parses a command string,
compiles a plan, and runs supported stages in native Mojo. It targets
the short, read-only commands that coding agents run over and over.
Inspired by [zash](https://github.com/lee101/zash). MIT licensed.

[Quick start](#quick-start) · [Cookbook](#cookbook) · [Supported commands](#native-subset) · [Embedding](#architecture-and-embedding) · [Tests and benchmarks](#checks-and-timing)

## Quick start

On Linux x86-64 with Pixi, GNU binutils, glibc and a C linker:

```sh
git clone https://github.com/lee101/mash.git
cd mash
pixi run build
./mash --native-only -c "cut -d ' ' -f1 examples/requests.txt | sort | uniq -c"
```

The three stages share a process. The bundled [request log](examples/requests.txt)
gives this status-code histogram:

```text
      5 200
      1 201
      2 404
      2 500
```

Use `--explain` to check the execution route without running the command.
Use `--native-only` if you never want a Bash fallback.

```sh
pixi run build
./mash -c 'ls -A | head -n 20 && pwd && rg -n Program engine.mojo'
./mash --explain -c 'cat parser.mojo | grep -F Error | wc -l'  # native
./mash --native-only -c 'rg -q Plan compiler.mojo && echo found'
./mash --native-only -c "sed -n '1,20p' engine.mojo | cut -d ' ' -f1 | tr a-z A-Z | uniq"
./mash --explain -c 'echo "$HOME"'                            # bash
```

With Mojo
1.1.0.dev2026081105 already installed, `bash build.sh` also works. The
executable targets the build CPU and links libc, not Python or Mojo's
worker runtime. The serial bootstrap uses the pinned compiler's allocation
and diagnostic ABI, with stack collection disabled. Review the symbol
mapping and rerun the tests before changing compilers.

## Execution boundary

* `-c` parses and lowers **the entire expression** before executing it.
  Unsupported syntax or commands replace Mash with `/bin/bash -c` using
  the original argument, never a reconstructed command or a replayed prefix.
  Runtime I/O errors do not retry through Bash.
* `--native-only -c` returns 125 on unsupported input without running it.
  `--explain -c` prints `native` or `bash` without executing the commands.
  Planning may query filesystem metadata.
* Neither mode is a sandbox. The default can execute arbitrary shell code,
  and native commands can read files and special devices. Keep existing
  approvals, isolation, timeouts and output limits around agent tool calls.

## Cookbook

Each of the 72 lines below is a separate expression to pass to `./mash -c` from
the repository root. Quote the **whole** expression so your outer shell
doesn't handle the pipes. For example:

```sh
./mash --native-only -c "sed -n '3,6p' examples/requests.txt | cat -n"
```

`tests.py` extracts every cookbook line, checks that Mash plans it as
native, and compares stdout, stderr and exit status with Bash.

### Check files and branch

```mash
[ -f examples/requests.txt ] && echo found
test -d examples && ls examples
[ ! -s examples/requests.txt ] || echo nonempty
test -n 'two words' && [ 12 -gt 3 ] && echo yes
! grep -q DELETE examples/requests.txt && echo clean
: ready; echo 'start' # a comment, not an argument
```

### Read from a file as stdin

```mash
wc -l < examples/requests.txt
< examples/requests.txt head -2
tr A-Z a-z <examples/requests.txt | head -1
sort -u < examples/requests.txt | wc -l
grep POST < examples/requests.txt | cut -d ' ' -f1
sed -n '2,4p' < examples/requests.txt | cat -n
```

### Select fields and records

```mash
awk '{print $1,$NF}' examples/requests.txt
awk 'NR<=3 {print NR,$2,$3}' examples/requests.txt
awk 'NF==3' examples/requests.txt | wc -l
awk '{print $3}' < examples/requests.txt | sort | uniq -c
printf '%s\n' a:1 b:2 | awk -F: '{print $2,$1}'
grep 404 examples/requests.txt | awk '{print NR,$NF}'
```

### Generate sequences

```mash
seq 5
seq 10 -2 2
seq -w 8 12 | head -3
seq 0 5 40 | tail -3
seq 100 | head -20 | tail -4 | wc -l
seq 10 | awk 'NR>7 {print NR,$1}'
```

### Inspect a file

```mash
head -3 examples/requests.txt
tail -n +4 examples/requests.txt | head -3
tail -2 examples/requests.txt | cat -n
cat -n examples/requests.txt | sed -n '3,6p'
wc -l examples/requests.txt
wc -c examples/requests.txt
```

### Find requests

```mash
rg -n POST examples/requests.txt
grep -Fi get examples/requests.txt | head -2
rg -F /favicon.ico examples/requests.txt
grep -x '404 GET /old' examples/requests.txt
grep -v /health examples/requests.txt | wc -l
rg -m 2 /jobs examples/requests.txt | cut -d ' ' -f1
rg -n '^404 |^500 ' examples/requests.txt
rg -n 'POST|DELETE' examples/requests.txt -A1
grep -En '^200 |/health$' examples/requests.txt | head -3
grep -n -e /jobs -e /health examples/requests.txt
rg 'favicon\.ico$' examples/requests.txt
```

### Edit without modifying the file

```mash
sed -n '3,6p' examples/requests.txt
sed -n '1,2p;6p;9,10p' examples/requests.txt
sed '1,2d' examples/requests.txt | head -2
sed -n '/POST/p' examples/requests.txt
sed '/404/!d' examples/requests.txt
sed 's#/docs#/guide#g' examples/requests.txt | grep guide
sed '/500/s/POST/RETRY/' examples/requests.txt | grep RETRY
```

### Extract and translate fields

```mash
cut -d ' ' -f2,3 examples/requests.txt | head -2
cut -b1-3 examples/requests.txt | sort -u
cut -d ' ' -f2 examples/requests.txt | tr A-Z a-z | sort -u
cut -d ' ' -f3 examples/requests.txt | tr -d / | head -3
echo 'one     two' | tr -s ' '
printf '%s\n' red green blue | tr '[:lower:]' '[:upper:]'
```

### Group and count

```mash
cut -d ' ' -f1 examples/requests.txt | sort | uniq -c
cut -d ' ' -f3 examples/requests.txt | sort -ur
sort examples/requests.txt | uniq -d
sort examples/requests.txt | uniq -u
sort examples/requests.txt | uniq -c | sort -r | head -2
grep GET examples/requests.txt | cut -d ' ' -f3 | sort -u | wc -l
```

### Work with paths

```mash
ls -A examples | head -5
basename examples/requests.txt .txt
dirname examples/requests.txt
dirname src/a src/b tests/c | sort -u
basename 'build output/log file.txt' .txt
ls examples | grep -F .txt && pwd
```

### Chain checks

```mash
grep -q 500 examples/requests.txt && echo errors
rg -q DELETE examples/requests.txt || echo 'no deletes'
false && echo skipped || echo recovered
true && echo ready; echo done
echo -n 'requests: '; cat examples/requests.txt | wc -l
printf '%s\n' ok ok failed | grep -xc ok
```

### Try edge cases

```mash
printf '%s\n' 'two words' '' last | cat -b
printf '%s\n' 'a|b' 'a&b' | grep -F 'a|b'
printf '%s\n' -n other | grep -e -n
echo -n 'no final newline' | wc -l
printf '%s\n' one two one | sort | uniq -c | wc -w
printf '%s\n' a:b plain c:d | cut -s -d: -f2
```

## Native subset

Mash supports 24 command names for noninteractive UTF-8 text, with
C-locale sorting and ASCII case folding. Use
ordinary, backslash-escaped, single- or double-quoted literal words. Lists
support newlines, `;`, `&&`, `||`, comments, backslash-newline continuation
and pipelines up to 64 commands. A pipeline returns its last command's
status (no pipefail); prefix `!` negates that status. A single `< file`
can feed the first stream reader. Output redirection, here-docs, descriptor
duplication and expansions still require Bash.

The CLI can also read a pipe from another program:

```sh
printf 'east:3\nwest:1\neast:4\n' | ./mash --native-only -c "cut -d: -f1 | sort | uniq -c"
```

Implicit stdin is limited to a single CLI pipeline, not a list such as
`head -1; cat`. For `rg`, supply a file or an upstream stage explicitly;
its automatic choice between stdin and recursive search stays in Bash.
Embedded plans and the Jojo session bridge do not read implicit stdin.

| Command | Fast path |
| --- | --- |
| `ls` | one directory, `-1`, `-a`, `-A`; one name per line |
| `pwd`, `true`, `false` | no options |
| `:` | no-op with literal arguments |
| `test`, `[ … ]` | file checks `-e -f -d -s`, string length `-n -z`, string comparisons, signed decimal comparisons and negation |
| `seq` | integer `[FIRST [STEP]] LAST`, including descending ranges and `-w`; up to 15 decimal digits |
| `awk` | one projection or filter, whitespace or single ASCII separator via `-F`, fields, `NR`, `NF`, `$NF`, simple NR/NF comparisons |
| `echo`, `printf` | single-line arguments; optional `echo -n`; printf format exactly `%s\n` |
| `basename`, `dirname` | one name with optional suffix for basename; one or more paths for dirname |
| `cat` | one file or pipeline pass-through, `-n` or `-b` for numbering |
| `head`, `tail` | default 10, `-N`, `-nN` or `-n N`, file or pipe; also `tail -n +N` |
| `sed` | single script, optional `-n` and `-e`, print, delete or literal substitution; also numeric print lists under `-n` |
| `cut` | `-f`, `-b`, `-c` with ranges, ASCII `-d` and `-s`; file or pipe |
| `tr` | stream input; ASCII translations, ranges, selected classes, `-d` or `-s` |
| `sort` | C-locale text order; `-r`, `-u`, or both. In-memory only |
| `uniq` | adjacent runs, optionally `-c` (counts), `-d` (repeated) or `-u` (singletons) |
| `grep`, `rg` | one file or pipe, `-Fivnx`, repeated `-e PATTERN`, anchors, `-A N`, `-m N`, terminal `-c` or `-q` |
| `wc` | one file or final pipeline stage; one of `-l` (LF), `-w` (GNU C locale: printable non-space bytes start words) or `-c` (bytes) |

Search supports literal text with optional leading `^` and trailing `$`.
`rg` and `grep -E` also accept literal alternatives and escaped regex
punctuation, e.g. `rg -n '^def |^struct |stage\.limit' engine.mojo`.
Use `-F` for literal punctuation including pipes. Positive after-context
(`-A3` or `-A 3`) merges adjacent groups, prints `--` between separate
groups and uses `-` for numbered context lines. Combining context with
`-m`, `-q` or `-c` requires Bash.

Examples: `sed -n '10,20p'`, `sed '1d'`, `sed '/debug/!d'`,
`sed 's#old#new#g'`, `cut -d: -f1,3-`, `tr '[:lower:]' '[:upper:]'`.
Sed addresses can be a positive line number, numeric range (including
`N,$`), or a literal search between slashes. Negation is supported.
With `sed -n '24,43p;94,123p;248,280p'`, Mash scans once and stops at
line 280. Overlapping print ranges repeat lines in input order. Sed regex,
replacement backreferences, in-place editing and other multi-command
scripts require Bash. Translation cannot alter LF. Byte cuts
must leave valid UTF-8; splitting a code point can cause a runtime error.

Use `head -20`, not `head 20`: Bash treats 20 as a filename.
Expansions, output redirection, general regex, recursive directory search and
external commands require Bash. Native execution does not consult shell
functions, PATH overrides, aliases, startup files or tool configuration.
It does not emulate terminal formatting, binary-file detection, exotic
filenames, all error diagnostics or SIGPIPE behavior. Use Bash directly
when these distinctions matter.

## Architecture and embedding

`parser.mojo` produces literal command and pipeline nodes.
File predicates run only on executed branches. For `seq`, leading head and
tail windows are folded into an index interval before numbers are formatted.
For example, `seq 1000000000 | tail -2` formats only two numbers. A following
`wc -l` or `wc -w` can count that interval without generating rows.
`compiler.mojo` lowers them to source, edit, filter, window and count operators.
This is runtime plan compilation, not a machine-code JIT. `engine.mojo`
borrows one getline buffer across stages and stops reading when a head or
match limit is satisfied. Directory names are materialized; for short
`ls | head` pipelines a bounded max-heap reduces sorting work.
Direct file and stdin counts (including plain `cat file | wc -w`) bypass
line splitting. Mash reads 64 KiB blocks, adds byte lengths directly for
`-c`, and uses SIMD for newlines and ASCII word starts. Blocks containing
non-ASCII or non-whitespace control bytes use scalar word counting.
Sed skips unmatched substitutions and stops early on bounded quiet print
ranges. Contiguous cut fields and byte ranges borrow the line buffer.
Awk projections reuse field offsets across records. A final ASCII case
conversion uses SIMD directly in the output batch for short rows.
Tail scans seekable files backward in 16 KiB blocks and retains
at most N rows for intermediate streams. Long lines and large N still cost
memory. For `sort | head -K` and `sort | tail -K`, including reverse sorts,
a heap retains at most K rows and only those rows are sorted at the end.
Other sorts (including `-u`) materialize all rows. Both paths count the
entire sort input toward the 64 MiB row payload and 1,000,000 row limits
and return an error if either is exceeded. These limits don't include allocation
overhead. Use GNU sort directly for larger inputs. Output batches up to
64 KiB, so this is not a line-buffered monitor.
The vendored MIT [mash-search](https://github.com/lee101/mash-search)
matcher probes first and last bytes of candidate starts in SIMD batches.

```mojo
from engine import Program

def main() raises:
    var plan = Program("rg -q Program engine.mojo")
    print(plan.run())
    print(plan.run())  # reuse the plan, reread current input
```

Construction raises on unsupported input. The library never executes Bash.
A plan is mutable: run it serially, with stable working directory and input
types. Output goes to the process's stdout.

### Jojo session bridge

The [Jojo branch](https://github.com/lee101/hermes-agent/tree/jojo) can call
`mash --session-v1` inside its local foreground wrapper. The parent passes
`MASH_EXPRESSION` and a single-line `MASH_PIPE_MARKER` in the child environment,
not argv. This mode **never invokes Bash**. A planning miss returns 125 with
no output so the parent can evaluate the original command in its own shell.
After execution, stdout ends with LF, the marker, space-separated native
statuses for the last pipeline run, the marker again and LF. A nonzero
command status is not a request to replay the command. As there are no OS
pipes between native stages, early termination does not synthesize SIGPIPE
statuses. This is an integration protocol, not an authority boundary.

## Checks and timing

Tests also require Python 3, Bash, GNU coreutils, grep, sed, awk and ripgrep.

```sh
pixi run test                       # build, Mojo units and CLI behavior
python3 tests.py -v                 # CLI only, after building
python3 tests.py -k readme          # cookbook only
python3 tests.py -k checkout        # real source-inspection commands
python3 bench.py --checkout --runs 21
python3 bench.py --runs 20          # verify output before timing
python3 bench.py --runs 21 --baseline /path/to/previous/mash
```

The nine Mojo suites cover parsing, directory listings, sed, cut, tr, awk,
predicates, sequences and repeated plan execution. The CLI suite compares 500 seeded pipeline
compositions plus the cookbook and targeted cases against Bash. It also
checks unsupported syntax, no partial execution, session markers, quoting,
UTF-8, long rows and missing final newlines. These are behavioral checks,
not a line-coverage percentage or a guarantee of Bash compatibility.
The benchmark alternates fresh process launches with warm filesystem caches.

### Evaluate and benchmark individual tools

```sh
python3 bench.py --tools --eval             # 49 checks across 24 commands
python3 bench.py --tool awk --tool tr --eval
python3 bench.py --tool cut --runs 21
python3 bench.py --tools --runs 21 --baseline /path/to/previous/mash
python3 bench.py --checkout --eval          # real files, no timings
```

Each tool has at least two probes in `bench.py`. The harness compares
stdout, stderr and exit status with Bash under `LC_ALL=C`, including
expected status 1 for false predicates and missing matches. It runs Mash
with `--native-only` and checks each timed result against the reference.
Timings include startup, any surrounding pipeline and output capture;
they do not isolate the cost of a single operator.

In 21 interleaved runs on a shared Linux host, the median of the 49
per-expression speed ratios was 2.36x versus Bash and 0.99x versus
Mash `d70e57e`. Some short commands were slower than before. The largest
improvements were on the 16,384-row generated file (median ms):

| Expression | Bash | d70e57e | Mash | vs previous |
| --- | ---: | ---: | ---: | ---: |
| `cut -b 5-9,1-3,2-4 data` | 9.239 | 11.012 | 3.556 | 3.10x |
| `tr a-z A-Z < data` | 8.199 | 16.509 | 5.995 | 2.75x |
| `awk '{print NR,NF,$2}' data` | 17.754 | 14.884 | 7.424 | 2.00x |
| `awk 'NF==3 {print $2}' data \| wc -l` | 16.117 | 13.725 | 7.529 | 1.82x |

### Checkout commands at d70e57e

`--checkout` runs 36 read-only commands against Mash's own source files.
All 36 ran with `--native-only` (4 on `8245b6e`). The CLI suite checks
stdout, stderr and exit status against Bash. These commands were selected
to exercise the new paths, not to estimate coverage of arbitrary scripts.

On one shared Linux host, the median of the 36 Bash/Mash time ratios
was 3.64x (21 launches per command, including startup). Examples in ms:

| Expression | Bash | Mash |
| --- | ---: | ---: |
| `sed -n '24,43p;94,123p;248,280p' engine.mojo` | 4.829 | 1.574 |
| `rg -n '^def \|^struct ' engine.mojo \| head -12` | 7.455 | 1.579 |
| `rg -n -A17 'block_counts\|heap_windows' tests.py` | 6.467 | 1.825 |

### Synthetic benchmarks at 8245b6e

One shared Linux host, median wall time in ms, 21 runs per command,
including startup. Previous Mash is `fca0a2e`. The last column divides
previous time by current time; below 1x means slower.

| Expression | Bash | Previous Mash | Mash | vs previous |
| --- | ---: | ---: | ---: | ---: |
| `pwd && echo ok` | 2.992 | 1.272 | 1.443 | 0.88x |
| `ls entries \| head -20 && pwd` | 6.237 | 1.920 | 2.030 | 0.95x |
| `cat data \| grep -F needle \| head -20` | 5.807 | 1.349 | 1.419 | 0.95x |
| `rg -F needle data \| wc -l` | 8.356 | 3.831 | 3.780 | 1.01x |
| `sed -n '100,120p' data \| cut -d ' ' -f2 \| tr a-z A-Z \| uniq` | 7.134 | 1.714 | 1.637 | 1.05x |
| `sed 's/needle/match/g' data \| grep -F match \| wc -l` | 10.649 | 5.092 | 5.133 | 0.99x |
| `tail -n 20 data \| cut -d ' ' -f1` | 5.457 | 1.487 | 1.504 | 0.99x |
| `cut -d ' ' -f2 data \| uniq \| wc -l` | 9.803 | 4.149 | 4.341 | 0.96x |
| `[ -s data ] && awk 'NR<=12 {print $2}' data \| sort -u` | 11.186 | 1.760 | 1.797 | 0.98x |
| `seq 100000 \| tail -5 \| wc -l` | 6.092 | 1.320 | 1.378 | 0.96x |
| `wc -l data` | 5.480 | 3.067 | 2.122 | 1.45x |
| `cat data \| wc -w` | 39.115 | 5.179 | 2.302 | 2.25x |
| `cat data \| wc -c` | 7.216 | 3.010 | 1.948 | 1.54x |
| `sort data \| head -10` | 10.362 | 13.009 | 3.299 | 3.94x |
| `sort -r data \| head -10` | 10.840 | 13.008 | 6.818 | 1.91x |
| `sort data \| tail -10` | 10.148 | 19.208 | 6.604 | 2.91x |

The table uses 512 directory entries or 16,384 text lines with ascending
keys. Some short commands were slower than the previous build.

In a separate memory check, `sort data | head -10` on 250,000 rows with
random keys used 1,152 KiB peak RSS versus 26,112 KiB previously (median
of three native launches under GNU time, output checked against Bash).
Each 64-byte row was a 16-digit hex key from Python `Random(101).getrandbits(64)`,
a space, 46 dots and LF.

These synthetic results aren't general shell, recursive search or end-to-end
agent speedups. Bash fallback adds overhead compared with invoking Bash directly.
