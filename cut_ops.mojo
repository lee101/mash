"""Compile cut field or byte selections into ordered, non-overlapping runs."""

comptime Run = Tuple[Int, Int]
comptime MAX_INDEX = 9223372036854775807


def _index(digits: Span[UInt8, _]) raises -> Int:
    var n = 0
    for byte in digits:
        var digit = Int(byte) - 48
        if digit < 0 or digit > 9 or n > (MAX_INDEX - digit) // 10:
            raise Error("invalid cut index")
        n = n * 10 + digit
    if n == 0:
        raise Error("cut indices start at 1")
    return n


def _runs(spec: StringSlice, mut ranges: List[Run]) raises:
    var data = spec.as_bytes()
    var start = 0
    var dash = -1
    for i in range(len(data) + 1):
        if i < len(data) and data[i] != 44:
            if data[i] == 45:
                if dash >= 0: raise Error("invalid cut range")
                dash = i
            continue
        var lo: Int
        var hi: Int
        if dash < 0:
            lo = _index(data[start:i])
            hi = lo
        else:
            if start == dash and dash + 1 == i:
                raise Error("empty cut range")
            lo = 1 if dash == start else _index(data[start:dash])
            hi = MAX_INDEX if dash + 1 == i else _index(data[dash + 1:i])
            if hi < lo: raise Error("decreasing cut range")
        ranges.append((lo - 1, hi))
        start = i + 1
        dash = -1

    # Input coordinates are one-based inclusive; runs are zero-based half-open.
    sort(Span(ranges))
    var count = 0
    for i in range(len(ranges)):
        var lo, hi = ranges[i]
        if count and lo <= ranges[count - 1][1]:
            hi = max(hi, ranges[count - 1][1])
            ranges[count - 1] = (ranges[count - 1][0], hi)
        else:
            ranges[count] = (lo, hi)
            count += 1
    while len(ranges) > count:
        _ = ranges.pop()


struct CutOp(Copyable, Movable):
    var runs: List[Run]
    var delim: UInt8
    var suppress: Bool
    var fields: Bool

    def __init__(out self, args: List[String]) raises:
        if not args or args[0] != "cut": raise Error("expected cut")
        self.runs = List[Run]()
        self.delim = 9
        self.suppress = False
        self.fields = False
        var custom = False
        var i = 1
        while i < len(args):
            if args[i] == "-s":
                self.suppress = True
                i += 1
                continue
            if args[i] == "--" and i + 1 == len(args): break
            var flag = args[i].as_bytes()
            if len(flag) < 2 or flag[0] != 45:
                raise Error("unexpected cut operand")
            var key = flag[1]
            if key != 100 and key != 102 and key != 98 and key != 99:
                raise Error("unsupported cut option")
            var offset = 2
            if len(flag) == 2:
                i += 1
                if i == len(args): raise Error("missing cut argument")
                offset = 0
            var value = args[i].as_bytes()[offset:]
            if key == 100:  # -d
                if len(value) != 1 or value[0] >= 128 or value[0] == 10:
                    raise Error("cut needs one ASCII delimiter")
                self.delim = value[0]
                custom = True
            else:
                if self.runs: raise Error("multiple cut selections")
                self.fields = key == 102
                _runs(StringSlice(unsafe_from_utf8=value), self.runs)
            i += 1
        if not self.runs or (not self.fields and (custom or self.suppress)):
            raise Error("invalid cut options")

    def field_span(self, data: Span[UInt8, _]) -> Run:
        """Borrow a contiguous run of fields; -1 means suppress this record."""
        var lo, hi = self.runs[0]
        var field = 0
        var start = 0
        for i in range(len(data)):
            if data[i] != self.delim: continue
            field += 1
            if field == hi: return (start, i)
            if field == lo: start = i + 1
        if not field:
            if self.suppress: return (-1, -1)
            return (0, len(data))
        if field < lo: return (0, 0)
        return (start, len(data))

    def apply(self, line: StringSlice) raises -> String:
        var data = line.as_bytes()
        var result = List[UInt8]()
        if not self.fields:
            for r in self.runs:
                if r[0] >= len(data): break
                result.extend(data[r[0]:min(len(data), r[1])])
            result.append(10)
            # Byte ranges can split a UTF-8 code point. Never construct invalid text.
            return String(StringSlice(from_utf8=result[:]))

        var run = 0
        var start = 0
        var field = 0
        var emitted = False
        for i in range(len(data) + 1):
            if i < len(data) and data[i] != self.delim: continue
            if i == len(data) and field == 0:
                if self.suppress: return ""
                return String(line) + "\n"
            if field >= self.runs[run][0]:
                if emitted: result.append(self.delim)
                result.extend(data[start:i])
                emitted = True
            field += 1
            if field == self.runs[run][1]:
                run += 1
                if run == len(self.runs): break
            start = i + 1
        result.append(10)
        return String(unsafe_from_utf8=result^)
