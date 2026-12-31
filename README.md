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
| `head` | default 10, `-N` or `-n N`, file or pipe |
| `grep`, `rg` | literal pattern, one file or pipe, `-Fivn`, `-m N`, terminal `-c` or `-q` |
| `wc -l` | final pipeline stage; counts newline bytes |

Use `head -20`, not `head 20`: Bash treats 20 as a filename.
Expansions, redirection, regex, recursive directory search and general
external commands require Bash. Native execution does not consult shell
functions, PATH overrides, aliases, startup files or tool configuration.
It does not emulate terminal formatting, binary-file detection, exotic
filenames, all error diagnostics or SIGPIPE behavior. Use Bash directly
when these distinctions matter.

## Architecture and embedding

`parser.mojo` produces literal command and pipeline nodes.
`compiler.mojo` lowers them to source, filter, limit and count operators.
This is runtime plan compilation, not a machine-code JIT. `engine.mojo`
borrows one getline buffer across stages and stops reading when a head or
match limit is satisfied. Directory names are materialized; for short
`ls | head` pipelines a bounded max-heap reduces sorting work.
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

## Checks and timing

`pixi run test` runs the Mojo parser, listing and plan-reuse checks plus
`python3 tests.py` for differential checks against Bash, GNU tools and
ripgrep. Run `python3 bench.py --runs 20` after building. It checks output
parity and alternates fresh process launches with warm filesystem caches.

One shared Linux host, median wall time in ms, 20 pairs, including startup:

| Expression | Bash | Mash |
| --- | ---: | ---: |
| `pwd && echo ok` | 2.672 | 1.281 |
| `ls entries \| head -20 && pwd` | 5.420 | 1.640 |
| `cat data \| grep -F needle \| head -20` | 6.500 | 1.639 |
| `rg -F needle data \| wc -l` | 7.545 | 3.555 |

These are small synthetic command workloads (512 entries or 16,384
text lines), not general shell, recursive search or end-to-end agent
speedups. Bash fallback adds overhead compared with invoking Bash directly.
