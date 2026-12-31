"""Compile a small, literal-only subset of grep and rg regular expressions."""
from mojo_search import contains_bytes


@fieldwise_init
struct Term(Copyable, Movable):
    var text: String
    var prefix: Bool
    var suffix: Bool

    @always_inline
    def matches(self, line: Span[UInt8, _], fold: Bool, exact: Bool) -> Bool:
        var n = self.text.byte_length()
        if len(line) < n: return False
        if exact or (self.prefix and self.suffix):
            if len(line) != n: return False
        if n == 0: return True
        if self.prefix: return contains_bytes(line[:n], self.text, fold)
        if self.suffix: return contains_bytes(line[len(line) - n:], self.text, fold)
        return contains_bytes(line, self.text, fold)


def _meta(b: UInt8) -> Bool:
    for c in ".*+?[](){}^$|\\".as_bytes():
        if b == c: return True
    return False


def compile_terms(mut terms: List[Term], pattern: String, fixed: Bool, extended: Bool) raises:
    if pattern.find("\n") >= 0: raise Error("multiline pattern")
    if fixed:
        terms.append(Term(pattern, False, False))
        return
    var data = pattern.as_bytes()
    var i = 0
    while True:
        var prefix = i < len(data) and data[i] == 94
        i += Int(prefix)
        var literal = List[UInt8](capacity=min(32, len(data) - i))
        while i < len(data) and data[i] != 124 and data[i] != 36:
            if data[i] == 92 and extended:
                i += 1
                if i == len(data) or not _meta(data[i]):
                    raise Error("unsupported search escape")
            elif _meta(data[i]):
                raise Error("regex requires external search")
            literal.append(data[i])
            i += 1
        var suffix = i < len(data) and data[i] == 36
        i += Int(suffix)
        terms.append(Term(String(unsafe_from_utf8=literal^), prefix, suffix))
        if i == len(data): return
        if not extended or data[i] != 124: raise Error("unsupported search expression")
        i += 1
