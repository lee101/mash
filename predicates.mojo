"""Bash test/[ predicates: validate shape up front and stat only on execution."""

from std.os import stat
from std.pathlib import Path


def _decimal(value: String) raises -> Int:
    var data = value.as_bytes()
    var neg = value.startswith("-")
    var start = Int(neg or value.startswith("+"))
    if start == len(data): raise Error("expected a decimal integer")
    # Accumulate negative values to cover INT64_MIN without overflowing.
    var n = 0
    for i in range(start, len(data)):
        var digit = Int(data[i]) - 48
        if digit < 0 or digit > 9: raise Error("expected a decimal integer")
        if n < -922337203685477580 or (
            n == -922337203685477580 and digit > 7 + Int(neg)
        ):
            raise Error("integer out of range")
        n = n * 10 - digit
    return n if neg else -n


def _file_test(op: String, name: String) -> Bool:
    if not name: return False
    try:
        var info = stat(Path(name))
        var kind = Int(info.st_mode) & 0o170000
        if name.endswith("/") and kind != 0o040000: return False
        if op == "-e": return True
        if op == "-f": return kind == 0o100000
        if op == "-d": return kind == 0o040000
        return info.st_size > 0
    except:
        return False


def _binary(left: String, op: String, right: String) raises -> Bool:
    if op == "=" or op == "==": return left == right
    if op == "!=": return left != right
    if op == "<": return left < right
    if op == ">": return left > right
    if op not in ("-eq", "-ne", "-lt", "-le", "-gt", "-ge"):
        raise Error("unsupported binary test")
    var a = _decimal(left)
    var b = _decimal(right)
    if op == "-eq": return a == b
    if op == "-ne": return a != b
    if op == "-lt": return a < b
    if op == "-le": return a <= b
    if op == "-gt": return a > b
    return a >= b


def _test[evaluate: Bool](args: List[String]) raises -> Bool:
    if not args or args[0] not in ("test", "["): raise Error("expected test or [")
    var end = len(args)
    if args[0] == "[":
        if end < 2 or args[end - 1] != "]": raise Error("missing ]")
        end -= 1
    var i = 1
    var negate = False
    # A three-argument binary operator takes precedence over a literal '!'.
    while end - i > 1 and args[i] == "!":
        if end - i == 3 and args[i + 1] in ("=", "==", "!=", "<", ">", "-eq", "-ne", "-lt", "-le", "-gt", "-ge"):
            break
        if args[i + 1] in ("-a", "-o"): raise Error("compound test requires Bash")
        negate = not negate
        i += 1
    var count = end - i
    if count == 0: return False
    if count == 1: return Bool(args[i]) != negate
    if count == 3: return _binary(args[i], args[i + 1], args[i + 2]) != negate
    if count != 2: raise Error("compound test requires Bash")
    ref op = args[i]
    ref value = args[i + 1]
    if op == "-n": return Bool(value) != negate
    if op == "-z": return Bool(value) == negate
    if op not in ("-e", "-f", "-d", "-s"): raise Error("unsupported unary test")
    if value.startswith("/dev/fd/") or value in ("/dev/stdin", "/dev/stdout", "/dev/stderr"):
        raise Error("shell file descriptor test requires Bash")
    comptime if evaluate:
        return _file_test(op, value) != negate
    return False


def validate_predicate(args: List[String]) raises:
    _ = _test[False](args)


def predicate(args: List[String]) -> Bool:
    try:
        return _test[True](args)
    except:
        return False
