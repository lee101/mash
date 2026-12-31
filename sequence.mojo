"""Lazy GNU seq for decimal integers, with optional equal-width padding."""


def _operand(text: String) raises -> Int:
    var data = text.as_bytes()
    var start = Int(text.startswith("-") or text.startswith("+"))
    # At most 15 digits leaves room for endpoint differences and i * step
    # in a signed 64-bit Int and avoids floating-point rounding differences.
    if start == len(data) or len(data) - start > 15:
        raise Error("unsupported seq operand")
    var n = 0
    for c in data[start:]:
        if c < 48 or c > 57: raise Error("expected decimal integer")
        n = n * 10 + Int(c) - 48
    if text.startswith("-"):
        if not n: raise Error("signed zero requires GNU seq")
        return -n
    return n


def _width(text: String) -> Int:
    return text.byte_length() - Int(text.startswith("+"))


struct Sequence(Copyable, Movable):
    var first: Int
    var step: Int
    var count: Int
    var width: Int

    def __init__(out self, args: List[String]) raises:
        if not args or args[0] != "seq": raise Error("expected seq")
        var i = 1
        var padded = i < len(args) and args[i] in ("-w", "--equal-width")
        if padded: i += 1
        if i < len(args) and args[i] == "--": i += 1
        var n = len(args) - i
        if n < 1 or n > 3: raise Error("expected seq [FIRST [STEP]] LAST")
        self.first = _operand(args[i]) if n > 1 else 1
        self.step = _operand(args[i + 1]) if n == 3 else 1
        var last = _operand(args[len(args) - 1])
        if not self.step: raise Error("zero step")
        self.width = max(_width(args[i]), _width(args[len(args) - 1])) if padded else 0
        self.count = 0
        if self.step > 0 and last >= self.first:
            self.count = (last - self.first) // self.step + 1
        elif self.step < 0 and last <= self.first:
            self.count = (self.first - last) // (-self.step) + 1

    def row(self, i: Int) -> String:
        var value = self.first + i * self.step
        if not self.width: return String(value)
        var digits = String(abs(value))
        var result = String()
        if value < 0: result += "-"
        for _ in range(self.width - digits.byte_length() - Int(value < 0)):
            result.write("0")
        result += digits
        return result^
