"""A pre-parsed sed edit or numeric print list over logical lines."""
from mojo_search import contains_bytes


def _spaces(data: Span[UInt8, _], mut i: Int):
    while i < len(data) and (data[i] == 32 or data[i] == 9):
        i += 1


def _address(data: Span[UInt8, _], mut i: Int) raises -> Int:
    var n = 0
    while i < len(data) and data[i] >= 48 and data[i] <= 57:
        if n > 2_000_000_000:
            raise Error("large sed address")
        n = n * 10 + Int(data[i]) - 48
        i += 1
    if n == 0:
        raise Error("expected positive sed address")
    _spaces(data, i)
    return n


def _range(data: Span[UInt8, _], mut i: Int) raises -> Tuple[Int, Int]:
    var first = _address(data, i)
    if i == len(data) or data[i] != 44: return first, first
    i += 1
    _spaces(data, i)
    if i < len(data) and data[i] == 36:
        i += 1
        _spaces(data, i)
        return first, -1
    return first, max(first, _address(data, i))


def _literal(
    data: Span[UInt8, _], mut i: Int, delimiter: UInt8, pattern: Bool
) raises -> String:
    var bytes = List[UInt8]()
    while i < len(data):
        var c = data[i]
        i += 1
        if c == delimiter:
            return String(unsafe_from_utf8=bytes^)
        if c == 92:
            if i == len(data): raise Error("incomplete escape")
            c = data[i]
            i += 1
            if c != delimiter and c != 92:
                if pattern:
                    if c != 46 and c != 42 and c != 91 and c != 94 and c != 36:
                        raise Error("unsupported BRE escape")
                elif c != 38:
                    raise Error("unsupported replacement escape")
        elif pattern:
            if c == 46 or c == 42 or c == 91 or c == 94 or c == 36:
                raise Error("regex requires sed")
        elif c == 38:
            raise Error("match expansion requires sed")
        bytes.append(c)
    raise Error("missing substitution delimiter")


struct SedOp(Copyable, Movable):
    var first: Int
    var last: Int
    var quiet: Bool
    var action: UInt8
    var needle: String
    var replacement: String
    var all_matches: Bool
    var address: String
    var negate: Bool
    var extra: List[Tuple[Int, Int]]

    def __init__(out self):
        self.first = 1
        self.last = -1
        self.quiet = False
        self.action = 0
        self.needle = String()
        self.replacement = String()
        self.all_matches = False
        self.address = String()
        self.negate = False
        self.extra = List[Tuple[Int, Int]]()

    def __init__(out self, script: String, quiet: Bool) raises:
        self = Self()
        self.quiet = quiet
        if script.find("\n") >= 0 or script.find("\r") >= 0:
            raise Error("multiline script")
        var data = script.as_bytes()
        var i = 0
        _spaces(data, i)
        if i < len(data) and data[i] == 47:
            i += 1
            self.address = _literal(data, i, 47, True)
            if not self.address: raise Error("empty address")
            _spaces(data, i)
        elif i < len(data) and data[i] >= 48 and data[i] <= 57:
            self.first, self.last = _range(data, i)
        if i < len(data) and data[i] == 33:
            self.negate = True
            i += 1
            _spaces(data, i)
        if i == len(data):
            raise Error("missing sed action")
        self.action = data[i]
        i += 1
        if self.action == 115:  # s
            if i == len(data): raise Error("missing delimiter")
            var delim = data[i]
            if delim != 47 and delim != 35 and delim != 124 and delim != 58 and delim != 64:
                raise Error("unsupported delimiter")
            i += 1
            self.needle = _literal(data, i, delim, True)
            if not self.needle:
                raise Error("previous regex required")
            self.replacement = _literal(data, i, delim, False)
            if i < len(data) and data[i] == 103:
                self.all_matches = True
                i += 1
        elif self.action != 112 and self.action != 100:  # p, d
            raise Error("unsupported sed action")
        _spaces(data, i)
        if quiet and self.action == 112 and not self.negate and not self.address:
            while i < len(data) and data[i] == 59:
                i += 1
                _spaces(data, i)
                if i == len(data): break
                self.extra.append(_range(data, i))
                if i == len(data) or data[i] != 112: raise Error("expected print")
                i += 1
                _spaces(data, i)
        if i != len(data):
            raise Error("unsupported sed suffix")

    @always_inline
    def copies(self, number: Int, address_match: Bool = True) -> Int:
        """Number of unmodified copies; -1 means a substitution is required."""
        var selected = number >= self.first and (self.last < 0 or number <= self.last) and address_match
        if self.extra:
            var count = Int(selected)
            for span in self.extra:
                count += Int(number >= span[0] and (span[1] < 0 or number <= span[1]))
            return count
        if selected == self.negate:
            return Int(not self.quiet)
        if self.action == 112:
            return 1 + Int(not self.quiet)
        if self.action == 100 or self.quiet:
            return 0
        return -1 if self.action == 115 else 1

    def last_input(self) -> Int:
        if self.quiet and self.action == 112 and not self.negate:
            var end = self.last
            for span in self.extra:
                if end < 0 or span[1] < 0: return -1
                end = max(end, span[1])
            return end
        return -1

    def apply(self, line: StringSlice, number: Int) raises -> String:
        var copies = self.copies(number, not self.address or contains_bytes(line.as_bytes(), self.address))
        if copies == 0:
            return ""
        if copies > 1:
            var repeated = String()
            for _ in range(copies):
                repeated += line
                repeated += "\n"
            return repeated^
        if copies == 1:
            return String(line, "\n")
        if not self.all_matches:
            var index = line.find(self.needle)
            if index < 0:
                return String(line, "\n")
            var bytes = line.as_bytes()
            var result = String(StringSlice(unsafe_from_utf8=bytes[:index]), self.replacement)
            result += StringSlice(unsafe_from_utf8=bytes[index + self.needle.byte_length():])
            result += "\n"
            return result^
        var output = line.replace(self.needle, self.replacement)
        output += "\n"
        return output^
