from std.ffi import external_call
from parser import parse, Pipeline
from compiler import Plan, Window, lower, HEAD, FILTER, COUNT, SED, CUT, TR, UNIQ, TAIL, SKIP
from listing import listing
from mojo_search import contains_bytes

comptime Bytes = Pointer[UInt8, MutUntrackedOrigin]
comptime BATCH = 65536


def _flush(mut buffer: List[UInt8]) raises:
    if buffer:
        print(StringSlice(from_utf8=buffer[:]), end="")
        buffer.clear()


def _emit(mut buffer: List[UInt8], line: Span[UInt8, _], newline: Bool) raises:
    if len(buffer) + len(line) + Int(newline) > BATCH:
        _flush(buffer)
    if len(line) >= BATCH:
        print(StringSlice(from_utf8=line), end="\n" if newline else "")
        return
    buffer.extend(line)
    if newline: buffer.append(10)


def _words(line: Span[UInt8, _]) -> Int:
    var count = 0
    var inside = False
    for b in line:
        var space = b == 32 or (b >= 9 and b <= 13)
        count += Int(not inside and not space)
        inside = not space
    return count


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
        elif stage.op == UNIQ:
            if stage.seen > 1 and stage.pattern.as_bytes() == line: return
            stage.pattern = String(StringSlice(from_utf8=line))
            terminated = True
        elif stage.op == TAIL:
            ref window = plan.windows[stage.slot]
            if len(window.rows) < stage.limit:
                window.rows.append(String(StringSlice(from_utf8=line)))
            else:
                window.rows[window.next] = String(StringSlice(from_utf8=line))
                window.next = (window.next + 1) % stage.limit
            window.terminated = terminated
            return
        elif stage.op == SED:
            ref edit = plan.edits[stage.slot]
            var copies = edit.copies(stage.seen, not edit.address or contains_bytes(line, edit.address))
            if stage.seen == stage.limit: plan.stop = True
            if copies == 0: return
            if copies == 2:
                var upstream_stop = plan.stop
                plan.stop = False
                _line(plan, line, True, i + 1)
                if plan.stop: return
                plan.stop = upstream_stop
                _line(plan, line, terminated, i + 1)
                return
            if copies < 0 and contains_bytes(line, edit.needle):
                var edited = edit.apply(StringSlice(from_utf8=line), stage.seen)
                if edited and (terminated or edited.byte_length() > 1):
                    _line(plan, edited.as_bytes()[:edited.byte_length() - 1], terminated, i + 1)
                return
        elif stage.op == CUT:
            ref cut = plan.cuts[stage.slot]
            if cut.fields and len(cut.runs) == 1:
                var lo, hi = cut.field_span(line)
                if lo >= 0:
                    _line(plan, line[lo:hi], True, i + 1)
                return
            var fields = cut.apply(StringSlice(from_utf8=line))
            if fields:
                _line(plan, fields.as_bytes()[:fields.byte_length() - 1], True, i + 1)
            return
        elif stage.op == TR:
            var text = plan.translations[stage.slot].apply(StringSlice(from_utf8=line))
            if terminated or text:
                _line(plan, text.as_bytes(), terminated, i + 1)
            return
        elif stage.op == FILTER:
            if contains_bytes(line, stage.pattern, stage.fold) == stage.invert:
                return
            stage.matched += 1
            if stage.quiet or stage.matched == stage.limit:
                plan.stop = True
            if stage.quiet or stage.count_only:
                return
            terminated = True
            if stage.number:
                var numbered = String(stage.seen) + ":" + String(StringSlice(from_utf8=line))
                _line(plan, numbered.as_bytes(), True, i + 1)
                return
    _emit(plan.output, line, terminated)


def _flush_windows(mut plan: Plan) raises:
    # A tail is a barrier. Each downstream stage receives only the retained
    # suffix; an earlier head stopping the source must not truncate the suffix.
    for i in range(len(plan.stages)):
        if plan.stages[i].op != TAIL: continue
        var slot = plan.stages[i].slot
        var window = Window()
        swap(window, plan.windows[slot])
        plan.stop = False
        var n = len(window.rows)
        for j in range(n):
            ref row = window.rows[(window.next + j) % n]
            _line(plan, row.as_bytes(), j + 1 < n or window.terminated, i + 1)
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
    var path = plan.file + "\x00"
    var f = external_call["fopen", Int](path.unsafe_ptr(), mode.unsafe_ptr())
    if not f: raise Error("cannot open input")
    var buf = Int(0)
    var cap = Int(0)
    var invalid = False
    var start = 0
    if not plan.stop and plan.stages and plan.stages[0].op == TAIL:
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


def _generate(pipe: Pipeline, mut plan: Plan) raises:
    if plan.file:
        _file(plan)
        return
    ref args = pipe.commands[0].args
    if args[0] == "true" or args[0] == "false": return
    if args[0] == "echo":
        if not plan.stop:
            var text = String()
            for i in range(1, len(args)):
                if i > 1: text += " "
                text += args[i]
            _line(plan, text.as_bytes(), True)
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
        if plan.windows:
            _flush_windows(plan)
    except:
        status = 2 if pipe.commands[0].args[0] in ("rg", "grep", "ls", "sed") else 1
    try:
        _flush(plan.output)
    except:
        plan.output.clear()
        status = 1
    if status:
        var msg = String("mash: cannot read input\n")
        _ = external_call["write", Int](Int(2), msg.unsafe_ptr(), msg.byte_length())
    if pipe.commands[0].args[0] == "false":
        status = 1
    plan.source_status = status
    if len(pipe.commands) == 1 and status: return status
    if plan.stages:
        ref last = plan.stages[len(plan.stages) - 1]
        ref name = pipe.commands[len(pipe.commands) - 1].args[0]
        if last.op == COUNT:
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

    def __init__(out self, source: String) raises:
        self.ast = parse(source)
        self.last_pipeline = 0
        self.plans = List[Plan]()
        for pipe in self.ast:
            self.plans.append(lower(pipe))

    def run(mut self) -> Int:
        var status = 0
        for i in range(len(self.ast)):
            ref op = self.ast[i].connector
            if (status != 0 and op == "&&") or (status == 0 and op == "||"):
                continue
            ref plan = self.plans[i]
            plan.stop = False
            for j in range(len(plan.windows)):
                plan.windows[j] = Window()
            for j in range(len(plan.stages)):
                ref stage = plan.stages[j]
                stage.seen = 0
                stage.matched = 0
                if stage.limit == 0:
                    plan.stop = True
            self.last_pipeline = i
            status = execute(self.ast[i], plan)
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
            if i: result += " "
            result += String(code)
        return result^
