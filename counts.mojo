"""Block reductions for wc when no upstream stage transforms the input."""
from std.ffi import external_call
from std.sys.info import simd_width_of


@always_inline
def _space[w: Int](x: SIMD[DType.uint8, w]) -> SIMD[DType.bool, w]:
    return x.eq(32) | (x - 9).lt(5)


def scalar_words(data: Span[UInt8, _], mut previous: UInt8) -> Int:
    # GNU wc in LC_ALL=C: only printable bytes start words; controls
    # other than whitespace neither start nor end them.
    var inside = not Bool(_space[1](previous))
    var count = 0
    for b in data:
        if _space[1](b):
            inside = False
        elif not inside and b >= 33 and b <= 126:
            count += 1
            inside = True
    previous = 65 if inside else 32
    return count


@always_inline
def _exceptional[w: Int](x: SIMD[DType.uint8, w]) -> SIMD[DType.bool, w]:
    return (x - 32).gt(94) & ~_space(x)


def count_block[words: Bool](data: Span[UInt8, _], mut previous: UInt8) -> Int:
    comptime W = simd_width_of[DType.uint8]()
    if not data: return 0
    var p = data.unsafe_ptr()
    var i = 0
    var count = 0
    var exceptional = SIMD[DType.bool, W](fill=False)
    comptime if words:
        if _exceptional[1](data[0]): return scalar_words(data, previous)
        # Handle the block boundary before loading overlapping vectors.
        count = Int(_space[1](previous) & ~_space[1](data[0]))
        i = 1
    while i + W <= len(data):
        # Reduce before any byte lane can wrap, even on all-newline input.
        var end = i + min((len(data) - i) // W, 240) * W
        var lanes = SIMD[DType.uint8, W](0)
        while i < end:
            var current = p.unsafe_load[width=W](i)
            comptime if words:
                exceptional |= _exceptional(current)
                var before = p.unsafe_load[width=W](i - 1)
                lanes += (_space(before) & ~_space(current)).cast[DType.uint8]()
            else:
                lanes += current.eq(10).cast[DType.uint8]()
            i += W
        count += Int(lanes.cast[DType.uint16]().reduce_add())
    comptime if words:
        if exceptional.reduce_or(): return scalar_words(data, previous)
    while i < len(data):
        comptime if words:
            if _exceptional[1](data[i]): return scalar_words(data, previous)
            count += Int(_space[1](data[i - 1]) & ~_space[1](data[i]))
        else:
            count += Int(data[i] == 10)
        i += 1
    previous = data[len(data) - 1]
    return count


def count_stream(f: Int, mode: String) -> Int:
    var block = List[UInt8](length=65536, fill=0)
    var previous = UInt8(32)
    var total = 0
    while True:
        var n = external_call["fread", Int](block.unsafe_ptr(), Int(1), len(block), f)
        if n == 0: return total
        if mode == "-c":
            total += n
        elif mode == "-w":
            total += count_block[True](block[:n], previous)
        else:
            total += count_block[False](block[:n], previous)
