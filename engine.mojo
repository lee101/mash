from std.ffi import external_call
from std.sys.info import simd_width_of
from parser import parse, Pipeline
from compiler import Plan, lower, HEAD, FILTER, COUNT, SED, CUT, TR, UNIQ, TAIL, SKIP, SORT, GROUP, NUMBER, AWK
from predicates import predicate
from listing import listing, preferred, sift_down
from counts import count_stream, scalar_words
from tr_ops import convert_case
from mojo_search import contains_bytes

comptime Bytes = Pointer[UInt8, MutUntrackedOrigin]
comptime BATCH = 65536


def _flush(mut buffer: List[UInt8]) raises:
    if buffer:
        print(_text(buffer[:]), end="")
        buffer.clear()


def _emit(mut buffer: List[UInt8], line: Span[UInt8, _], newline: Bool) raises:
    if len(buffer) + len(line) + Int(newline) > BATCH:
        _flush(buffer)
    if len(line) >= BATCH:
        print(_text(line), end="\n" if newline else "")
        return
    buffer.extend(line)
    if newline: buffer.append(10)


@always_inline
def _ascii(line: Span[UInt8, _]) -> Bool:
    # An overlapping final load avoids scalar tails on typical short rows.
    comptime W = simd_width_of[DType.uint8]()
    if len(line) < W:
        for b in line:
            if b >= 128: return False
        return True
    var p = line.unsafe_ptr()
    var bits = p.unsafe_load[width=W](len(line) - W)
    var i = 0
    while i < len(line) - W:
        bits |= p.unsafe_load[width=W](i)
        i += W
    return not bits.gt(127).reduce_or()


@always_inline
def _text(line: Span[UInt8, _]) raises -> StringSlice[line.origin]:
    if _ascii(line): return StringSlice(unsafe_from_utf8=line)
    return StringSlice(from_utf8=line)


def _words(line: Span[UInt8, _]) -> Int:
    var previous = UInt8(32)
    return scalar_words(line, previous)


def _padded(value: Int, width: Int) -> String:
    var digits = String(value)
    var result = String()
    for _ in range(width - digits.byte_length()):
        result.write(" ")
    result += digits
    return result^


def _emit_group(mut plan: Plan, i: Int) raises:
    ref stage = plan.stages[i]
    var count = stage.matched
    stage.matched = 0
    if not count or (stage.slot == 100 and count == 1) or (stage.slot == 117 and count > 1):
        return
    var value = String()
    if stage.slot == 99:  # GNU uniq -c: right-align in a seven-column field.
        value = _padded(count, 7)
        value += " "
    value += stage.pattern
    _line(plan, value.as_bytes(), True, i + 1)


def _line(mut plan: Plan, line: Span[UInt8, _], newline: Bool, start: Int = 0) raises:
    var terminated = newline
    for i in range(start, len(plan.stages)):
        ref stage = plan.stages[i]
        stage.seen += 1
        if stage.op == HEAD:
            if stage.seen == stage.limit:
                plan.stop = True
        elif stage.op == COUNT:
            if stage.pattern == "-c":
                stage.matched += len(line) + Int(terminated)
            elif stage.pattern == "-w":
                stage.matched += _words(line)
            elif terminated:
                stage.matched += 1
            return
        elif stage.op == SKIP:
            if stage.seen < stage.limit: return
        elif stage.op == NUMBER:
            if len(line) or stage.pattern == "-n":
                stage.matched += 1
                var text = _padded(stage.matched, 6) + "\t" + String(_text(line))
                _line(plan, text.as_bytes(), terminated, i + 1)
                return
        elif stage.op == UNIQ:
            if stage.seen > 1 and stage.pattern.as_bytes() == line: return
            stage.pattern = String(_text(line))
            terminated = True
        elif stage.op == GROUP:
            if stage.matched and stage.pattern.as_bytes() == line:
                stage.matched += 1
                return
            if stage.matched:
                var upstream_stop = plan.stop
                plan.stop = False
                _emit_group(plan, i)
                if plan.stop: return
                plan.stop = upstream_stop
            plan.stages[i].pattern = String(_text(line))
            plan.stages[i].matched = 1
            return
        elif stage.op == SORT:
            ref window = plan.windows[stage.slot]
            window.size += len(line)
            if window.size > 64 * 1024 * 1024 or stage.seen > 1000000:
                plan.sort_overflow = True
                raise Error("sort input exceeds in-memory limit")
            var row = _text(line)
            var k = stage.limit
            if k > 0 and len(window.rows) == k:
                if preferred(row, window.rows[0], window.largest):
                    window.rows[0] = String(row)
                    sift_down(window.rows, 0, k, window.largest)
            else:
                window.rows.append(String(row))
                if k > 0 and len(window.rows) == k:
                    for j in range(k // 2):
                        sift_down(window.rows, k // 2 - j - 1, k, window.largest)
            return
        elif stage.op == TAIL:
            ref window = plan.windows[stage.slot]
            if len(window.rows) < stage.limit:
                window.rows.append(String(_text(line)))
            else:
                window.rows[window.next] = String(_text(line))
                window.next = (window.next + 1) % stage.limit
            window.terminated = terminated
            return
        elif stage.op == SED:
            ref edit = plan.edits[stage.slot]
            var copies = edit.copies(stage.seen, not edit.address or contains_bytes(line, edit.address))
            if stage.seen == stage.limit: plan.stop = True
            if copies == 0: return
            if copies > 1:
                var upstream_stop = plan.stop
                plan.stop = False
                for _ in range(copies - 1):
                    _line(plan, line, True, i + 1)
                    if plan.stop: return
                plan.stop = upstream_stop
                _line(plan, line, terminated, i + 1)
                return
            if copies < 0 and contains_bytes(line, edit.needle):
                var edited = edit.apply(_text(line), stage.seen)
                if edited and (terminated or edited.byte_length() > 1):
                    _line(plan, edited.as_bytes()[:edited.byte_length() - 1], terminated, i + 1)
                return
        elif stage.op == AWK:
            if stage.seen == stage.limit: plan.stop = True
            # Project owns its output, so downstream awk stages can reuse the spans.
            var row = _text(line)
            var fields = plan.awk[stage.slot].project(row, stage.seen, plan.field_spans)
            if fields:
                _line(plan, fields.as_bytes()[:fields.byte_length() - 1], True, i + 1)
            return
        elif stage.op == CUT:
            ref cut = plan.cuts[stage.slot]
            if len(cut.runs) == 1:
                if cut.fields:
                    var lo, hi = cut.field_span(line)
                    if lo >= 0:
                        _line(plan, line[lo:hi], True, i + 1)
                else:
                    var lo, hi = cut.runs[0]
                    var slice = line[min(lo, len(line)):min(hi, len(line))]
                    _ = _text(slice)
                    _line(plan, slice, True, i + 1)
                return
            var fields = cut.apply(_text(line))
            if fields:
                _line(plan, fields.as_bytes()[:fields.byte_length() - 1], True, i + 1)
            return
        elif stage.op == TR:
            var mode = plan.translations[stage.slot].case_mode
            if mode and i + 1 == len(plan.stages) and len(line) < BATCH:
                if len(plan.output) + len(line) + Int(terminated) > BATCH:
                    _flush(plan.output)
                var pos = len(plan.output)
                plan.output.extend(line)
                if mode == 1:
                    convert_case[True](plan.output, pos)
                else:
                    convert_case[False](plan.output, pos)
                if terminated: plan.output.append(10)
                return
            var text = plan.translations[stage.slot].apply(_text(line))
            if terminated or text:
                _line(plan, text.as_bytes(), terminated, i + 1)
            return
        elif stage.op == FILTER:
            var hit = False
            for term in stage.terms:
                if term.matches(line, stage.fold, stage.exact):
                    hit = True
                    break
            var selected = hit != stage.invert
            var separator = False
            if selected:
                if stage.after:
                    separator = stage.matched != 0 and stage.seen > stage.context_end + 1
                    stage.context_end = stage.seen + stage.after
                stage.matched += 1
                if stage.quiet or stage.matched == stage.limit:
                    plan.stop = True
                if stage.quiet or stage.count_only:
                    return
            elif stage.seen > stage.context_end:
                return
            var number = stage.seen if stage.number else 0
            if separator:
                var upstream_stop = plan.stop
                plan.stop = False
                _line(plan, StringSlice("--").as_bytes(), True, i + 1)
                if plan.stop: return
                plan.stop = upstream_stop
            terminated = True
            if number:
                var numbered = String(number) + (":" if selected else "-") + String(_text(line))
                _line(plan, numbered.as_bytes(), True, i + 1)
                return
    _emit(plan.output, line, terminated)


def _finish(mut plan: Plan) raises:
    # Drain barriers in pipeline order, including the last pending uniq run.
    # An upstream head stopping its source must not truncate buffered rows.
    for i in range(len(plan.stages)):
        var op = plan.stages[i].op
        if op == GROUP:
            plan.stop = False
            _emit_group(plan, i)
            continue
        if op != TAIL and op != SORT: continue
        var slot = plan.stages[i].slot
        var rows = List[String]()
        swap(rows, plan.windows[slot].rows)
        var reverse = plan.windows[slot].reverse
        var unique = plan.windows[slot].unique
        var offset = plan.windows[slot].next
        var terminated = plan.windows[slot].terminated
        plan.stop = False
        var n = len(rows)
        if op == SORT: sort(Span(rows))
        for j in range(n):
            var index = n - j - 1 if reverse else (offset + j) % n
            ref row = rows[index]
            if unique and index > 0 and row == rows[index - 1]: continue
            _line(plan, row.as_bytes(), j + 1 < n or terminated, i + 1)
            if plan.stop: break


def _seek_tail(f: Int, limit: Int) -> Bool:
    # Skip the final LF: it terminates the last row, not a new empty one.
    # Unseekable streams keep the same bounded ring as intermediate tails.
    if external_call["fseeko", Int32](f, Int(0), Int32(2)) != 0: return False
    var end = external_call["ftello", Int](f)
    var pos = end
    var remaining = limit
    var block = List[UInt8](length=16384, fill=0)
    while pos > 0:
        var n = min(pos, len(block))
        pos -= n
        if external_call["fseeko", Int32](f, pos, Int32(0)) != 0: break
        if external_call["fread", Int](block.unsafe_ptr(), Int(1), n, f) != n: break
        for j in range(n):
            var i = n - 1 - j
            if block[i] == 10 and pos + i + 1 != end:
                remaining -= 1
                if remaining == 0:
                    if external_call["fseeko", Int32](f, pos + i + 1, Int32(0)) == 0:
                        return True
                    external_call["rewind", NoneType](f)
                    return False
        if pos == 0:
            external_call["rewind", NoneType](f)
            return True
    external_call["rewind", NoneType](f)
    return False


def _file(mut plan: Plan) raises:
    var mode = String("r\x00")
    var f: Int
    if plan.stdin:
        var fd = external_call["dup", Int32](Int32(0))
        if fd < 0: raise Error("cannot duplicate stdin")
        f = external_call["fdopen", Int](fd, mode.unsafe_ptr())
        if not f: _ = external_call["close", Int32](fd)
    else:
        var path = plan.file + "\x00"
        f = external_call["fopen", Int](path.unsafe_ptr(), mode.unsafe_ptr())
    if not f: raise Error("cannot open input")
    if len(plan.stages) == 1 and plan.stages[0].op == COUNT:
        plan.stages[0].matched = count_stream(f, plan.stages[0].pattern)
        var read_error = external_call["ferror", Int32](f)
        _ = external_call["fclose", Int32](f)
        if read_error != 0: raise Error("read failed")
        return
    var buf = Int(0)
    var cap = Int(0)
    var invalid = False
    var start = 0
    if not plan.stdin and not plan.stop and plan.stages and plan.stages[0].op == TAIL:
        if _seek_tail(f, plan.stages[0].limit): start = 1
    while not plan.stop:
        var n = external_call["getline", Int](Pointer(to=buf), Pointer(to=cap), f)
        if n < 0: break
        var p = Bytes(unsafe_from_address=buf)
        var newline = p[unsafe_offset=n - 1] == 10
        # Borrow the getline buffer only until the next read.
        try:
            _line(plan, Span(unsafe_ptr=p, length=n - Int(newline)), newline, start)
        except:
            invalid = True
            break
    var failed = external_call["ferror", Int32](f)
    _ = external_call["fclose", Int32](f)
    external_call["free", NoneType](buf)
    if failed != 0 or invalid: raise Error("read failed")


def _path_part(path: String, parent: Bool) -> String:
    # Only split at ASCII slashes, never inside a UTF-8 code point.
    var data = path.as_bytes()
    var end = len(data)
    while end and data[end - 1] == 47: end -= 1
    if not end and len(data): return "/"
    var i = end
    while i and data[i - 1] != 47: i -= 1
    if not parent: return String(StringSlice(unsafe_from_utf8=data[i:end]))
    if not i: return "."
    while i > 1 and data[i - 1] == 47: i -= 1
    return String(StringSlice(unsafe_from_utf8=data[:i]))


def _generate(pipe: Pipeline, mut plan: Plan) raises:
    if plan.file or plan.stdin:
        _file(plan)
        return
    ref args = pipe.commands[0].args
    if args[0] in ("true", "false", ":", "test", "["): return
    if plan.sequence:
        ref seq = plan.sequence.value()
        # A sequence is random-access. Fold leading row windows before
        # formatting integers, even for descending or padded ranges.
        var lo = 0
        var hi = seq.count
        var start = 0
        for stage in plan.stages:
            if stage.op == HEAD:
                hi = min(hi, lo + stage.limit)
            elif stage.op == TAIL:
                lo = max(lo, hi - stage.limit)
            elif stage.op == SKIP:
                lo = min(hi, lo + stage.limit - 1)
            else:
                break
            start += 1
        if start < len(plan.stages) and plan.stages[start].op == COUNT:
            ref counter = plan.stages[start]
            if counter.pattern != "-c":
                counter.matched = hi - lo
                return
        for i in range(lo, hi):
            if plan.stop: break
            var row = seq.row(i)
            _line(plan, row.as_bytes(), True, start)
        return
    if args[0] == "basename" or args[0] == "dirname":
        if plan.stop: return
        var parent = args[0] == "dirname"
        var count = len(args) if parent else 2
        for i in range(1, count):
            var part = _path_part(args[i], parent)
            if not parent and len(args) == 3 and part != args[2] and part.endswith(args[2]):
                var n = part.byte_length() - args[2].byte_length()
                _line(plan, part.as_bytes()[:n], True)
            else:
                _line(plan, part.as_bytes(), True)
            if plan.stop: break
        return
    if args[0] == "printf":
        if plan.stop: return
        if len(args) == 2: _line(plan, "".as_bytes(), True)
        for i in range(2, len(args)):
            _line(plan, args[i].as_bytes(), True)
            if plan.stop: break
        return
    if args[0] == "echo":
        if not plan.stop:
            var text = String()
            var newline = len(args) < 2 or args[1] != "-n"
            var start = 1 if newline else 2
            for i in range(start, len(args)):
                if i > start: text.write(" ")
                text += args[i]
            if newline or text: _line(plan, text.as_bytes(), newline)
        return
    var k = -1
    if plan.stages and plan.stages[0].op == HEAD:
        k = plan.stages[0].limit
    var text = listing(args, k)
    if plan.stop: return
    if not plan.stages or (k >= 0 and len(plan.stages) == 1):
        print(text, end="")
        return
    var start = 0
    var bytes = text.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 10:
            _line(plan, bytes[start:i], True)
            if plan.stop: break
            start = i + 1


def execute(pipe: Pipeline, mut plan: Plan) -> Int:
    var status = 0
    try:
        _generate(pipe, plan)
        if plan.needs_finish:
            _finish(plan)
    except:
        status = 2 if pipe.commands[0].args[0] in ("rg", "grep", "ls", "sed") else 1
    try:
        _flush(plan.output)
    except:
        plan.output.clear()
        status = 1
    if status:
        var msg = String("mash: cannot read input\n")
        if pipe.input_path: status = 1
        if plan.sort_overflow:
            msg = "mash: sort exceeds 64 MiB or 1000000 rows\n"
            status = 2
        var sent = 0
        while sent < msg.byte_length():
            var ptr = msg.unsafe_ptr().unsafe_offset(sent)
            var n = external_call["write", Int](Int(2), ptr, msg.byte_length() - sent)
            if n <= 0: break
            sent += n
    ref source = pipe.commands[0].args
    if source[0] == "false":
        status = 1
    elif source[0] in ("test", "["):
        status = Int(not predicate(source))
    plan.source_status = status
    if status and (len(pipe.commands) == 1 or plan.sort_overflow): return status
    if plan.stages:
        ref last = plan.stages[len(plan.stages) - 1]
        ref name = pipe.commands[len(pipe.commands) - 1].args[0]
        if last.op == COUNT:
            if len(pipe.commands) == 1 and not pipe.input_path and not plan.stdin:
                print(last.matched, plan.file)
            else:
                print(last.matched)
        elif last.op == FILTER and name != "cat":
            if last.count_only and not last.quiet and last.limit != 0 and (name == "grep" or last.matched):
                print(last.matched)
            return Int(last.matched == 0)
    return 0


struct Program(Movable):
    """A reusable serial plan. Construction and execution never invoke Bash."""
    var ast: List[Pipeline]
    var plans: List[Plan]
    var last_pipeline: Int

    def __init__(out self, source: String, allow_stdin: Bool = False) raises:
        self.ast = parse(source)
        self.last_pipeline = 0
        self.plans = List[Plan]()
        for pipe in self.ast:
            var plan = lower(pipe)
            # A buffered reader can consume bytes belonging to a later command.
            if plan.stdin and (not allow_stdin or len(self.ast) != 1):
                raise Error("implicit stdin requires a standalone CLI pipeline")
            self.plans.append(plan^)

    def run(mut self) -> Int:
        var status = 0
        for i in range(len(self.ast)):
            ref op = self.ast[i].connector
            if (status != 0 and op == "&&") or (status == 0 and op == "||"):
                continue
            ref plan = self.plans[i]
            plan.stop = False
            plan.sort_overflow = False
            for j in range(len(plan.windows)):
                plan.windows[j].rows.clear()
                plan.windows[j].next = 0
                plan.windows[j].size = 0
                plan.windows[j].terminated = True
            for j in range(len(plan.stages)):
                ref stage = plan.stages[j]
                stage.seen = 0
                stage.matched = 0
                stage.context_end = 0
                if stage.limit == 0:
                    plan.stop = True
            self.last_pipeline = i
            status = execute(self.ast[i], plan)
            if self.ast[i].negate:
                status = Int(status == 0)
        return status

    def pipeline_status(self) -> String:
        """Statuses for the last pipeline actually run, including elided cats."""
        ref plan = self.plans[self.last_pipeline]
        ref commands = self.ast[self.last_pipeline].commands
        var result = String()
        var cursor = 0
        for i in range(len(commands)):
            ref name = commands[i].args[0]
            var code = plan.source_status if i == 0 else 0
            if name == "grep" or name == "rg":
                while plan.stages[cursor].op != FILTER:
                    cursor += 1
                if not code: code = Int(plan.stages[cursor].matched == 0)
                cursor += 1
            if i: result.write(" ")
            result.write(code)
        return result^
