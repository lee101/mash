"""Non-interactive ls and logical pwd for C-locale pipelines."""

from std.os import getenv, listdir, stat
from std.ffi import external_call
from std.pathlib import Path, cwd


def _options(args: List[String]) -> Tuple[Int, Int]:
    # Return the operand index (or len(args)) and dot mode: none, almost, all.
    var dots = 0
    var i = 1
    while i < len(args):
        ref arg = args[i]
        if arg == "--":
            i += 1
            break
        if not arg.startswith("-") or arg == "-":
            break
        if arg == "-a" or arg == "-1a" or arg == "-a1":
            dots = 2
        elif arg == "-A" or arg == "-1A" or arg == "-A1":
            dots = max(1, dots)
        elif arg != "-1":
            return (-1, 0)
        i += 1
    if i + 1 < len(args):
        return (-1, 0)
    return (i, dots)


def supports_listing(args: List[String]) -> Bool:
    if not args:
        return False
    if args[0] == "pwd":
        return len(args) == 1
    return args[0] == "ls" and _options(args)[0] >= 0


def _pwd() raises -> String:
    var logical = getenv("PWD")
    if logical.startswith("/") and logical.find("/./") < 0 and logical.find("/../") < 0 and not logical.endswith("/.") and not logical.endswith("/.."):
        var here = stat(Path("."))
        var claimed = stat(Path(logical))
        if here.st_dev == claimed.st_dev and here.st_ino == claimed.st_ino:
            return logical^
    return cwd().__fspath__()


@always_inline
def preferred(a: StringSlice, b: String, largest: Bool) -> Bool:
    var n = min(a.byte_length(), b.byte_length())
    if n:
        var order = external_call["memcmp", Int32](a.unsafe_ptr(), b.unsafe_ptr(), n)
        if order != 0: return order > 0 if largest else order < 0
    return a.byte_length() > b.byte_length() if largest else a.byte_length() < b.byte_length()


@always_inline
def _preferred(a: String, b: String, largest: Bool) -> Bool:
    return preferred(a, b, largest)


def sift_down(mut entries: List[String], var root: Int, count: Int, largest: Bool = False):
    """Keep the worst retained candidate at the root (min heap for largest K)."""
    while root * 2 + 1 < count:
        var child = root * 2 + 1
        if child + 1 < count and _preferred(entries[child], entries[child + 1], largest):
            child += 1
        if not _preferred(entries[root], entries[child], largest):
            break
        entries.swap_elements(root, child)
        root = child


def listing(args: List[String], limit: Int) raises -> String:
    if not supports_listing(args) or limit < -1:
        raise Error("unsupported listing")
    if args[0] == "pwd":
        if limit == 0:
            return ""
        var path = _pwd()
        if limit >= 0 and path.find("\n") >= 0:
            raise Error("multiline pwd")
        return path + "\n"

    var index, dots = _options(args)
    var directory = String(".")
    if index < len(args):
        directory = args[index]
        if not directory:
            raise Error("empty directory operand")
    var entries = listdir(Path(directory))
    if limit == 0:
        return ""
    if dots == 2:
        entries.append(".")
        entries.append("..")

    # Compact visible names in place. For a short head, keep a max heap
    # in the same prefix, so only the first k names need a full sort.
    var n = 0
    var partial = limit > 0 and limit < len(entries) // 2
    for i in range(len(entries)):
        if dots == 0 and entries[i].startswith("."):
            continue
        if limit > 0 and entries[i].find("\n") >= 0:
            raise Error("multiline filename")
        if partial and n == limit:
            if _preferred(entries[i], entries[0], False):
                entries.swap_elements(0, i)
                sift_down(entries, 0, n)
            continue
        if i != n:
            entries.swap_elements(i, n)
        n += 1
        if partial and n == limit:
            for j in range(n // 2):
                sift_down(entries, n // 2 - j - 1, n)
    sort(Span(entries)[:n])
    if limit > 0:
        n = min(limit, n)
    var result = String()
    for i in range(n):
        result += entries[i]
        result += "\n"
    return result^
