# Mash

Mash compiles a small, read-only subset of Bash command strings into
in-process Mojo pipelines. It is designed for short commands in coding
agents, in the spirit of [zash](https://github.com/lee101/zash). It is not
an interactive shell or a full Bash implementation.

```sh
pixi run build
./mash -c 'ls -A | head -n 20 && pwd && rg -n Program engine.mojo'
./mash --explain -c 'cat parser.mojo | grep -F Error | wc -l'  # native
./mash --native-only -c 'rg -q Plan compiler.mojo && echo found'
./mash --native-only -c "sed -n '1,20p' engine.mojo | cut -d ' ' -f1 | tr a-z A-Z | uniq"
./mash --explain -c 'echo "$HOME"'                            # bash
```

Use Linux x86-64 with glibc, GNU binutils and cc. With Mojo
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

## Native subset

Noninteractive UTF-8 text, C-locale sorting and ASCII case folding. Use
ordinary, backslash-escaped, single- or double-quoted literal words. Lists
support `;`, `&&`, `||` and pipelines up to 64 commands, with the last
command's status (no pipefail).

| Command | Fast path |
| --- | --- |
| `ls` | one directory, `-1`, `-a`, `-A`; one name per line |
| `pwd`, `true`, `false`, `echo` | no options; single-line echo arguments |
| `cat` | one file or pipeline pass-through |
| `head`, `tail` | default 10, `-N`, `-nN` or `-n N`, file or pipe; also `tail -n +N` |
| `sed` | single script, optional `-n` and `-e`, print, delete or literal substitution |
| `cut` | `-f`, `-b`, `-c` with ranges, ASCII `-d` and `-s`; file or pipe |
| `tr` | pipeline only; ASCII translations, ranges, selected classes, `-d` or `-s` |
| `uniq` | adjacent identical lines, no options |
| `grep`, `rg` | literal pattern, one file or pipe, `-Fivn`, `-m N`, terminal `-c` or `-q` |
| `wc` | final pipeline stage; one of `-l` (LF), `-w` (C whitespace) or `-c` (bytes) |

Examples: `sed -n '10,20p'`, `sed '1d'`, `sed '/debug/!d'`,
`sed 's#old#new#g'`, `cut -d: -f1,3-`, `tr '[:lower:]' '[:upper:]'`.
Sed addresses can be a positive line number, numeric range (including
`N,$`), or a literal search between slashes. Negation is supported.
Regular expressions, replacement backreferences, in-place editing and
multiple scripts require Bash. Translation cannot alter LF. Byte cuts
must leave valid UTF-8; splitting a code point can cause a runtime error.

Use `head -20`, not `head 20`: Bash treats 20 as a filename.
Expansions, redirection, regex, recursive directory search and general
external commands require Bash. Native execution does not consult shell
functions, PATH overrides, aliases, startup files or tool configuration.
It does not emulate terminal formatting, binary-file detection, exotic
filenames, all error diagnostics or SIGPIPE behavior. Use Bash directly
when these distinctions matter.

## Architecture and embedding

`parser.mojo` produces literal command and pipeline nodes.
`compiler.mojo` lowers them to source, edit, filter, window and count operators.
This is runtime plan compilation, not a machine-code JIT. `engine.mojo`
borrows one getline buffer across stages and stops reading when a head or
match limit is satisfied. Directory names are materialized; for short
`ls | head` pipelines a bounded max-heap reduces sorting work.
Sed skips unmatched substitutions and stops early on bounded quiet print
ranges. Contiguous cut fields borrow the line buffer. ASCII case conversion
uses SIMD. Tail scans seekable files backward in 16 KiB blocks and retains
at most N rows for intermediate streams. Long lines and large N still cost
memory. Output batches up to 64 KiB, so this is not a line-buffered monitor.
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

`pixi run test` runs the Mojo parser, listing, text operators and plan-reuse checks plus
`python3 tests.py` for differential checks against Bash, GNU tools and
ripgrep. Run `python3 bench.py --runs 20` after building. It checks output
parity and alternates fresh process launches with warm filesystem caches.

One shared Linux host, median wall time in ms, 20 pairs, including startup:

| Expression | Bash | Mash |
| --- | ---: | ---: |
| `pwd && echo ok` | 2.993 | 1.574 |
| `ls entries \| head -20 && pwd` | 6.299 | 1.954 |
| `cat data \| grep -F needle \| head -20` | 6.212 | 1.707 |
| `rg -F needle data \| wc -l` | 8.599 | 3.734 |
| `sed -n '100,120p' data \| cut -d ' ' -f2 \| tr a-z A-Z \| uniq` | 6.982 | 1.553 |
| `sed 's/needle/match/g' data \| grep -F match \| wc -l` | 10.982 | 5.334 |
| `tail -n 20 data \| cut -d ' ' -f1` | 4.982 | 1.469 |
| `cut -d ' ' -f2 data \| uniq \| wc -l` | 9.249 | 4.905 |

These are small synthetic command workloads (512 entries or 16,384
text lines), not general shell, recursive search or end-to-end agent
speedups. Bash fallback adds overhead compared with invoking Bash directly.
