"""Fixed-string search for byte-exact UTF-8 or ASCII case-insensitive matches."""
from std.sys.info import simd_width_of


@always_inline
def _fold[width: Int](x: SIMD[DType.uint8, width]) -> SIMD[DType.uint8, width]:
    return (x - 65).lt(26).select(x + 32, x)


def _match[fold: Bool](line: Span[UInt8, _], pattern: StringSlice) -> Bool:
    comptime W = simd_width_of[DType.uint8]()
    var m = pattern.byte_length()
    if m == 0:
        return True
    var stop = len(line) - m + 1
    if stop <= 0:
        return False
    var buf = line.unsafe_ptr()
    var pat = pattern.unsafe_ptr()
    var first = pat[unsafe_offset=0]
    var last = pat[unsafe_offset=m - 1]
    comptime if fold:
        first = _fold[1](first)
        last = _fold[1](last)
    var i = 0
    # A full block contains W valid *starts*, including its last probe.
    while i + W <= stop:
        var front = buf.unsafe_load[width=W](i)
        var back = buf.unsafe_load[width=W](i + m - 1)
        comptime if fold:
            front = _fold[W](front)
            back = _fold[W](back)
        var mask = front.eq(first) & back.eq(last)
        if mask.reduce_or():
            if m <= 2:
                return True
            for lane in range(W):
                if mask[lane] and _verify[fold](line, pattern, i + lane):
                    return True
        i += W
    while i < stop:
        if _verify[fold](line, pattern, i):
            return True
        i += 1
    return False


@always_inline
def _verify[fold: Bool](line: Span[UInt8, _], pattern: StringSlice, start: Int) -> Bool:
    var buf = line.unsafe_ptr()
    var pat = pattern.unsafe_ptr()
    for j in range(pattern.byte_length()):
        var a = buf[unsafe_offset=start + j]
        var b = pat[unsafe_offset=j]
        comptime if fold:
            a = _fold[1](a)
            b = _fold[1](b)
        if a != b:
            return False
    return True


def contains_literal(line: StringSlice, pattern: StringSlice, ignore_case: Bool = False) -> Bool:
    return contains_bytes(line.as_bytes(), pattern, ignore_case)


def contains_bytes(line: Span[UInt8, _], pattern: StringSlice, ignore_case: Bool = False) -> Bool:
    if ignore_case:
        return _match[True](line, pattern)
    return _match[False](line, pattern)


def _emit(
    line: StringSlice, pattern: StringSlice, ignore_case: Bool,
    numbered: Bool, invert: Bool, number: Int,
) -> Int:
    if contains_literal(line, pattern, ignore_case) == invert:
        return 0
    if numbered:
        print(number, ":", line, sep="")
    else:
        print(line)
    return 1


def search_file(
    path: String, pattern: String, ignore_case: Bool = False,
    line_numbers: Bool = False, invert: Bool = False, limit: Int = -1,
) raises -> Int:
    """Print selected UTF-8 lines. Return the number printed; -1 means unlimited."""
    if limit == 0:
        return 0
    var file = open(path, "r")
    var buf = List[UInt8](length=65536, fill=0)
    var carry = List[UInt8]()
    var hits = 0
    var number = 0
    while True:
        var n = file.read(buf[:])
        if n == 0:
            break
        var start = 0
        for i in range(n):
            if buf[i] != 10:
                continue
            number += 1
            if len(carry) > 0:
                carry.extend(buf[start:i])
                hits += _emit(StringSlice(from_utf8=carry[:]), pattern, ignore_case,
                              line_numbers, invert, number)
                carry.clear()
            else:
                hits += _emit(StringSlice(from_utf8=buf[start:i]), pattern, ignore_case,
                              line_numbers, invert, number)
            if hits == limit:
                return hits
            start = i + 1
        carry.extend(buf[start:n])
    if len(carry) > 0:
        hits += _emit(StringSlice(from_utf8=carry[:]), pattern, ignore_case,
                      line_numbers, invert, number + 1)
    return hits
