"""ASCII tr plans which never insert, remove or squeeze a record boundary."""

from std.sys.info import simd_width_of


def _expand(spec: String) raises -> List[UInt8]:
    if spec == "[:lower:]": return _expand("a-z")
    if spec == "[:upper:]": return _expand("A-Z")
    if spec == "[:digit:]": return _expand("0-9")
    if spec == "[:alpha:]": return _expand("A-Za-z")
    if spec == "[:alnum:]": return _expand("0-9A-Za-z")
    if spec == "[:blank:]": return _expand("\t ")
    if not spec or "[" in spec or "]" in spec:
        raise Error("unsupported tr set")
    var data = spec.as_bytes()
    var result = List[UInt8]()
    var i = 0
    while i < len(data):
        var lo = data[i]
        i += 1
        if lo == 92:
            if i == len(data): raise Error("trailing backslash")
            if data[i] == 116: lo = 9
            elif data[i] == 114: lo = 13
            elif data[i] != 92: raise Error("unsupported tr escape")
            i += 1
        var hi = lo
        if i + 1 < len(data) and data[i] == 45:
            hi = data[i + 1]
            if hi == 92 or hi < lo: raise Error("unsupported tr range")
            i += 2
        if hi >= 128 or (lo <= 10 and hi >= 10):
            raise Error("tr requires ASCII sets excluding LF")
        for b in range(Int(lo), Int(hi) + 1):
            result.append(UInt8(b))
    return result^


def _case[upper: Bool](line: StringSlice) -> String:
    comptime W = simd_width_of[DType.uint8]()
    comptime base = UInt8(97 if upper else 65)
    var n = line.byte_length()
    var buf = List[UInt8](length=n, fill=0)
    var src = line.unsafe_ptr()
    var dst = buf.unsafe_ptr()
    var i = 0
    while i + W <= n:
        var x = src.unsafe_load[width=W](i)
        dst.unsafe_store(i, (x - base).lt(26).select(x ^ 32, x))
        i += W
    while i < n:
        var x = src[unsafe_offset=i]
        buf[i] = x ^ 32 if x - base < 26 else x
        i += 1
    return String(unsafe_from_utf8=buf^)


struct TrOp(Copyable, Movable):
    var table: List[UInt16]
    var squeeze: List[Bool]
    var case_mode: Int

    def __init__(out self, args: List[String]) raises:
        if not args or args[0] != "tr": raise Error("expected tr")
        var i = 1
        var delete = i < len(args) and args[i] == "-d"
        var squash = i < len(args) and args[i] == "-s"
        if delete or squash: i += 1
        if i < len(args) and args[i] == "--":
            i += 1
        else:
            for k in range(i, len(args)):
                if args[k].startswith("-") and args[k] != "-":
                    raise Error("unsupported tr option")
        var count = len(args) - i
        if not ((count == 1 and (delete or squash)) or (count == 2 and not delete)):
            raise Error("invalid tr operands")
        var src = _expand(args[i])
        self.case_mode = 0
        self.table = List[UInt16]()
        self.squeeze = List[Bool]()
        var dst = List[UInt8]()
        if count == 2:
            ref a = args[i]
            ref b = args[i + 1]
            var upper = a == "[:lower:]" and b == "[:upper:]"
            var lower = a == "[:upper:]" and b == "[:lower:]"
            if not squash:
                if upper or (a == "a-z" and b == "A-Z"):
                    self.case_mode = 1
                    return
                if lower or (a == "A-Z" and b == "a-z"):
                    self.case_mode = -1
                    return
            dst = _expand(b)
            if not (upper or lower) and ("[" in b or ("[" in a and len(dst) != 1)):
                raise Error("unsupported tr class translation")
        for b in range(256):
            self.table.append(UInt16(b))
        if delete:
            for b in src: self.table[Int(b)] = 256
        elif count == 2:
            for j in range(len(src)):
                self.table[Int(src[j])] = UInt16(dst[min(j, len(dst) - 1)])
        if squash:
            self.squeeze = List[Bool](length=256, fill=False)
            if count == 1: dst = src^
            for b in dst: self.squeeze[Int(b)] = True

    def apply(self, line: StringSlice) raises -> String:
        if self.case_mode == 1: return _case[True](line)
        if self.case_mode == -1: return _case[False](line)
        var outbuf = List[UInt8](capacity=line.byte_length())
        var last = UInt16(256)
        for b in line.as_bytes():
            var x = self.table[Int(b)]
            if x == 256: continue
            if self.squeeze and x == last and self.squeeze[Int(x)]: continue
            outbuf.append(UInt8(x))
            last = x
        return String(unsafe_from_utf8=outbuf^)
