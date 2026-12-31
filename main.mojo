from std.ffi import external_call
from std.os import getenv
from engine import Program

comptime Bytes = Pointer[UInt8, MutUntrackedOrigin]


def dispatch(code: String, strict: Bool, explain: Bool) -> Int:
    var program: Program
    try:
        program = Program(code, allow_stdin=True)
    except:
        if explain:
            print("bash")
            return 0
        if strict: return 125
        # Mojo strings are length-delimited, including at the inline capacity.
        var sh = String("/bin/bash\x00")
        var name = String("bash\x00")
        var flag = String("-c\x00")
        var command = code + "\x00"
        _ = external_call["execl", Int32](sh.unsafe_ptr(), name.unsafe_ptr(), flag.unsafe_ptr(), command.unsafe_ptr(), Int(0))
        return 127
    if explain:
        print("native")
        return 0
    return program.run()


def session() -> Int:
    # The parent shell retains sole control of fallback. Never launch another
    # shell here: it would lose the caller's functions and session state.
    var marker = getenv("MASH_PIPE_MARKER")
    if not marker or marker.find("\n") >= 0: return 125
    var program: Program
    try:
        program = Program(getenv("MASH_EXPRESSION"))
    except:
        return 125
    var status = program.run()
    print("\n", marker, program.pipeline_status(), marker, sep="")
    return status


def cli(args: List[String]):
    if len(args) == 2 and args[1] == "--session-v1":
        external_call["exit", NoneType](Int32(session()))
        return
    var strict = len(args) == 4 and args[1] == "--native-only"
    var explain = len(args) == 4 and args[1] == "--explain"
    if (len(args) == 3 or strict or explain) and args[len(args) - 2] == "-c":
        var status = dispatch(args[len(args) - 1], strict, explain)
        if status:
            external_call["exit", NoneType](Int32(status))
        return
    print("usage: mash [--native-only | --explain] -c 'command'")
    if len(args) != 2 or args[1] != "--help":
        external_call["exit", NoneType](Int32(2))


@export("mash_entry")
def entry(argc: Int32, raw: Pointer[Bytes, MutUntrackedOrigin]) abi("C") -> Int32:
    var args = List[String]()
    for i in range(Int(argc)):
        var p = raw[unsafe_offset=i]
        var n = external_call["strlen", Int](p)
        try:
            args.append(String(StringSlice(from_utf8=Span(unsafe_ptr=p, length=n))))
        except:
            return 2
    cli(args)
    return 0


# Serial Linux runtime for the pinned compiler ABI. No stack collection.
@export("mash_trace")
def trace(count: Pointer[Int, MutUntrackedOrigin], skip: Int) abi("C") -> Int:
    count[] = 0
    return 0


@export("mash_alloc")
def alloc(alignment: Int, size: Int) abi("C") -> Int:
    var result = Int(0)
    var align = 64 if alignment <= 0 else max(8, alignment)
    if external_call["posix_memalign", Int32](Pointer(to=result), align, max(1, size)) != 0:
        external_call["abort", NoneType]()
    return result
