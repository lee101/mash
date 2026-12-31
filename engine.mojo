from std.ffi import external_call
from parser import parse, Pipeline
from compiler import Plan, lower, HEAD, FILTER, COUNT
from listing import listing
from mojo_search import contains_bytes

comptime Bytes = Pointer[UInt8, MutUntrackedOrigin]


def _line(mut plan: Plan, line: Span[UInt8, _], newline: Bool, start: Int = 0) raises:
    var terminated = newline
    for i in range(start, len(plan.stages)):
        ref stage = plan.stages[i]
        stage.seen += 1
        if stage.op == HEAD:
            if stage.seen == stage.limit:
                plan.stop = True
        elif stage.op == COUNT:
            if terminated: stage.matched += 1
            return
        else:
            if contains_bytes(line, stage.pattern, stage.fold) == stage.invert:
                return
            stage.matched += 1
            if stage.quiet or stage.matched == stage.limit:
                plan.stop = True
            if stage.quiet or stage.count_only:
                return
            terminated = True
            if stage.number and (i + 1 == len(plan.stages) or plan.stages[i + 1].op != COUNT):
                var numbered = String(stage.seen) + ":" + String(StringSlice(from_utf8=line))
                _line(plan, numbered.as_bytes(), True, i + 1)
                return
    print(StringSlice(from_utf8=line), end="\n" if terminated else "")


def _file(mut plan: Plan) raises:
    var mode = String("r")
    var f = external_call["fopen", Int](plan.file.unsafe_ptr(), mode.unsafe_ptr())
    if not f: raise Error("cannot open input")
    var buf = Int(0)
    var cap = Int(0)
    var invalid = False
    while not plan.stop:
        var n = external_call["getline", Int](Pointer(to=buf), Pointer(to=cap), f)
        if n < 0: break
        var p = Bytes(unsafe_from_address=buf)
        var newline = p[unsafe_offset=n - 1] == 10
        # Borrow the getline buffer only until the next read.
        try:
            _line(plan, Span(unsafe_ptr=p, length=n - Int(newline)), newline)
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
    except:
        var msg = String("mash: cannot read input\n")
        _ = external_call["write", Int](Int(2), msg.unsafe_ptr(), msg.byte_length())
        status = 2 if pipe.commands[0].args[0] in ("rg", "grep", "ls") else 1
    if pipe.commands[0].args[0] == "false":
        status = 1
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

    def __init__(out self, source: String) raises:
        self.ast = parse(source)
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
            for j in range(len(plan.stages)):
                ref stage = plan.stages[j]
                stage.seen = 0
                stage.matched = 0
                if stage.limit == 0:
                    plan.stop = True
            status = execute(self.ast[i], plan)
        return status
