"""Compile a single awk projection and optional record/field count filter."""

comptime RECORD = -1
comptime COUNT = -2
comptime LAST = -3


def _space(b: UInt8) -> Bool:
    return b == 32 or b == 9


def _skip(s: Span[UInt8, _], mut i: Int):
    while i < len(s) and _space(s[i]): i += 1


def _number(s: Span[UInt8, _], mut i: Int) raises -> Int:
    var start = i
    var n = 0
    while i < len(s) and s[i] >= 48 and s[i] <= 57:
        n = n * 10 + Int(s[i]) - 48
        if n > 1000000: raise Error("large awk constant")
        i += 1
    if start == i: raise Error("expected decimal integer")
    return n


def _variable(s: Span[UInt8, _], mut i: Int) raises -> Int:
    if i + 1 < len(s) and s[i] == 78:
        i += 2
        if s[i - 1] == 82: return RECORD
        if s[i - 1] == 70: return COUNT
    raise Error("unsupported awk variable")


struct AwkOp(Copyable, Movable):
    var delim: UInt8
    var projection: List[Int]
    var highest: Int
    var need_count: Bool
    var condition: Int
    var comparison: String
    var threshold: Int

    def __init__(out self, args: List[String]) raises:
        if len(args) < 2 or args[0] != "awk": raise Error("expected awk program")
        self.delim = 32
        if len(args) > 2:
            var sep: String
            if len(args) == 4 and args[1] == "-F":
                sep = args[2]
            elif len(args) == 3 and args[1].startswith("-F"):
                sep = String(StringSlice(unsafe_from_utf8=args[1].as_bytes()[2:]))
            else:
                raise Error("unsupported awk arguments")
            if sep == "\\t": sep = "\t"
            if sep.byte_length() != 1 or sep == "\\" or sep == "\n" or sep == "t":
                raise Error("expected one ASCII field separator")
            self.delim = sep.as_bytes()[0]
        self.projection = List[Int]()
        self.highest = 0
        self.need_count = False
        self.condition = 0
        self.comparison = ">"
        self.threshold = 0
        var s = args[len(args) - 1].as_bytes()
        var i = 0
        _skip(s, i)
        if i < len(s) and s[i] == 78:
            self.condition = _variable(s, i)
            self.need_count = self.condition == COUNT
            _skip(s, i)
            if i < len(s) and s[i] != 123:
                var start = i
                i += 1
                if i < len(s) and s[i] == 61: i += 1
                self.comparison = String(StringSlice(from_utf8=s[start:i]))
                if self.comparison not in ("==", "!=", "<", "<=", ">", ">="):
                    raise Error("expected awk comparison")
                _skip(s, i)
                self.threshold = _number(s, i)
                _skip(s, i)
            if i == len(s):
                self.projection.append(0)
                return
        if i == len(s) or s[i] != 123: raise Error("expected awk action")
        i += 1
        _skip(s, i)
        if i + 5 > len(s) or String(StringSlice(from_utf8=s[i:i + 5])) != "print":
            raise Error("expected awk print")
        i += 5
        if i < len(s) and not _space(s[i]) and s[i] != 36 and s[i] != 59 and s[i] != 125:
            raise Error("invalid awk keyword")
        _skip(s, i)
        if i < len(s) and (s[i] == 125 or s[i] == 59):
            self.projection.append(0)
        else:
            while True:
                var item: Int
                if i < len(s) and s[i] == 36:
                    i += 1
                    if i < len(s) and s[i] == 78:
                        if _variable(s, i) != COUNT: raise Error("unsupported dynamic field")
                        item = LAST
                    else:
                        item = _number(s, i)
                else:
                    item = _variable(s, i)
                self.projection.append(item)
                self.need_count = self.need_count or item == COUNT or item == LAST
                self.highest = max(self.highest, item)
                _skip(s, i)
                if i == len(s) or s[i] != 44: break
                i += 1
                _skip(s, i)
        if i < len(s) and s[i] == 59:
            i += 1
            _skip(s, i)
        if i == len(s) or s[i] != 125: raise Error("expected end of awk action")
        i += 1
        _skip(s, i)
        if i != len(s): raise Error("multiple awk actions")

    def last_input(self) -> Int:
        if self.condition == RECORD:
            if self.comparison == "<": return max(0, self.threshold - 1)
            if self.comparison in ("==", "<="): return self.threshold
        return -1

    def accepts(self, n: Int) -> Bool:
        if self.comparison == ">": return n > self.threshold
        if self.comparison == "<": return n < self.threshold
        if self.comparison == "==": return n == self.threshold
        if self.comparison == "!=": return n != self.threshold
        if self.comparison == "<=": return n <= self.threshold
        return n >= self.threshold

    def apply(self, line: StringSlice, number: Int) raises -> String:
        var spans = List[Tuple[Int, Int]]()
        return self.project(line, number, spans)

    def project(self, line: StringSlice, number: Int, mut spans: List[Tuple[Int, Int]]) raises -> String:
        if self.condition == RECORD and not self.accepts(number): return ""
        var data = line.as_bytes()
        spans.clear()
        var nf = 0
        var last = (0, len(data))
        # Retain just the requested prefix and final field, without copying strings.
        if len(data) and (self.need_count or self.highest):
            var start = 0
            for i in range(len(data) + 1):
                if i < len(data):
                    if self.delim == 32:
                        if not _space(data[i]): continue
                    elif data[i] != self.delim:
                        continue
                if self.delim != 32 or i > start:
                    nf += 1
                    last = (start, i)
                    if nf <= self.highest: spans.append(last)
                    if not self.need_count and nf == self.highest: break
                start = i + 1
        if self.condition == COUNT and not self.accepts(nf): return ""
        var result = String()
        for i in range(len(self.projection)):
            if i: result.write(" ")
            var key = self.projection[i]
            if key == RECORD: result.write(number)
            elif key == COUNT: result.write(nf)
            elif key == 0: result += line
            elif key == LAST or key <= nf:
                var a, b = last if key == LAST else spans[key - 1]
                result += StringSlice(unsafe_from_utf8=data[a:b])
        result += "\n"
        return result^
