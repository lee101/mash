"""Lower literal shell ASTs to fused line operators before any execution."""
from std.pathlib import Path
from parser import Pipeline
from listing import supports_listing
from sed_ops import SedOp
from cut_ops import CutOp
from tr_ops import TrOp
from predicates import validate_predicate
from sequence import Sequence
from awk_ops import AwkOp
from search_ops import Term, compile_terms

comptime HEAD = 1
comptime FILTER = 2
comptime COUNT = 3
comptime SED = 4
comptime CUT = 5
comptime TR = 6
comptime UNIQ = 7
comptime TAIL = 8
comptime SKIP = 9
comptime SORT = 10
comptime GROUP = 11
comptime NUMBER = 12
comptime AWK = 13


struct Stage(Copyable, Movable):
    var op: Int
    var limit: Int
    var pattern: String
    var fold: Bool
    var invert: Bool
    var number: Bool
    var quiet: Bool
    var count_only: Bool
    var exact: Bool
    var terms: List[Term]
    var after: Int
    var context_end: Int
    var seen: Int
    var matched: Int
    var slot: Int

    def __init__(out self, op: Int):
        self.op = op
        self.limit = 10 if op == HEAD or op == TAIL else -1
        self.pattern = String()
        self.fold = False
        self.invert = False
        self.number = False
        self.quiet = False
        self.count_only = False
        self.exact = False
        self.terms = List[Term]()
        self.after = 0
        self.context_end = 0
        self.seen = 0
        self.matched = 0
        self.slot = 0


struct Window(Copyable, Movable):
    var rows: List[String]
    var next: Int
    var terminated: Bool
    var reverse: Bool
    var largest: Bool
    var unique: Bool
    var size: Int

    def __init__(out self):
        self.rows = List[String]()
        self.next = 0
        self.terminated = True
        self.reverse = False
        self.largest = False
        self.unique = False
        self.size = 0


struct Plan(Copyable, Movable):
    var file: String
    var stdin: Bool
    var stages: List[Stage]
    var stop: Bool
    var source_status: Int
    var edits: List[SedOp]
    var cuts: List[CutOp]
    var translations: List[TrOp]
    var awk: List[AwkOp]
    var field_spans: List[Tuple[Int, Int]]
    var sequence: Optional[Sequence]
    var windows: List[Window]
    var output: List[UInt8]
    var needs_finish: Bool
    var sort_overflow: Bool

    def __init__(out self):
        self.file = String()
        self.stdin = False
        self.stages = List[Stage]()
        self.stop = False
        self.source_status = 0
        self.edits = List[SedOp]()
        self.cuts = List[CutOp]()
        self.translations = List[TrOp]()
        self.awk = List[AwkOp]()
        self.field_spans = List[Tuple[Int, Int]]()
        self.sequence = None
        self.windows = List[Window]()
        self.output = List[UInt8]()
        self.needs_finish = False
        self.sort_overflow = False


def _operand(mut plan: Plan, args: List[String], i: Int, first: Bool) raises:
    if i == len(args):
        if first:
            # rg chooses stdin vs directory search based on descriptor type.
            if args[0] == "rg": raise Error("implicit rg input requires Bash")
            plan.stdin = True
        return
    if first and i + 1 == len(args) and args[i] and not args[i].startswith("-"):
        if not Path(args[i]).is_dir():
            plan.file = args[i]
            return
    raise Error("expected one text file or pipeline input")


def _count(value: StringSlice) raises -> Int:
    if not value or value.byte_length() > 12:
        raise Error("unsupported count")
    var n = 0
    for b in value.as_bytes():
        if b < 48 or b > 57:
            raise Error("not decimal")
        n = n * 10 + Int(b) - 48
    return n


def _filter(mut plan: Plan, args: List[String], first: Bool, last: Bool) raises:
    var stage = Stage(FILTER)
    var fixed = False
    var ere = False
    var patterns = List[String]()
    var options_done = False
    var i = 1
    while i < len(args) and args[i].startswith("-") and args[i] != "-":
        if args[i] == "--":
            options_done = True
            i += 1
            break
        if args[i] == "-e":
            if i + 1 >= len(args): raise Error("missing pattern")
            patterns.append(args[i + 1])
            i += 2
            continue
        if args[i] == "--fixed-strings":
            fixed = True
            i += 1
            continue
        if args[i] == "-m" and i + 1 < len(args):
            stage.limit = _count(args[i + 1])
            i += 2
            continue
        if args[i].startswith("-m"):
            stage.limit = _count(StringSlice(unsafe_from_utf8=args[i].as_bytes()[2:]))
            i += 1
            continue
        var option = args[i].as_bytes()
        for j in range(1, len(option)):
            var b = option[j]
            if b == 70: fixed = True
            elif b == 65:
                if j + 1 == len(option):
                    i += 1
                    if i >= len(args): raise Error("missing context count")
                    stage.after = _count(args[i])
                else:
                    stage.after = _count(StringSlice(unsafe_from_utf8=option[j + 1:]))
                if stage.after == 0: raise Error("zero context differs between search tools")
                break
            elif b == 69 and args[0] == "grep": ere = True
            elif b == 99 and last: stage.count_only = True
            elif b == 113 and last: stage.quiet = True
            elif b == 105: stage.fold = True
            elif b == 110: stage.number = True
            elif b == 118: stage.invert = True
            elif b == 120: stage.exact = True
            else: raise Error("unsupported search option")
        i += 1
    if fixed and ere: raise Error("conflicting matchers")
    if not patterns:
        if i == len(args): raise Error("missing pattern")
        patterns.append(args[i])
        i += 1
    for pattern in patterns:
        compile_terms(stage.terms, pattern, fixed, ere or args[0] == "rg")
    # rg also accepts an after-context option following the file operand.
    if args[0] == "rg" and not options_done and i + 1 < len(args) and args[i + 1].startswith("-A"):
        if stage.after or not first: raise Error("ambiguous context")
        if i + 3 == len(args) and args[i + 1] == "-A":
            stage.after = _count(args[i + 2])
        elif i + 2 == len(args):
            stage.after = _count(StringSlice(unsafe_from_utf8=args[i + 1].as_bytes()[2:]))
        else:
            raise Error("unexpected context arguments")
        if not stage.after: raise Error("zero context")
        _operand(plan, [args[0], args[i]], 1, first)
    else:
        _operand(plan, args, i, first)
    if stage.after and (stage.limit >= 0 or stage.quiet or stage.count_only):
        raise Error("context with limited or suppressed output")
    plan.stages.append(stage^)


def _sed(mut plan: Plan, args: List[String], first: Bool) raises:
    var i = 1
    var quiet = False
    while i < len(args):
        if args[i] == "-n":
            quiet = True
        elif args[i] == "-e" or args[i] == "--":
            i += 1
            break
        elif args[i].startswith("-"):
            raise Error("unsupported sed option")
        else:
            break
        i += 1
    if i >= len(args): raise Error("missing sed script")
    _operand(plan, args, i + 1, first)
    var stage = Stage(SED)
    stage.slot = len(plan.edits)
    var edit = SedOp(args[i], quiet)
    stage.limit = edit.last_input()
    plan.edits.append(edit^)
    plan.stages.append(stage^)


def _sort(mut plan: Plan, args: List[String], first: Bool) raises:
    var window = Window()
    var i = 1
    while i < len(args) and args[i].startswith("-"):
        if args[i] == "--":
            i += 1
            break
        if args[i] == "-": raise Error("explicit stdin")
        for b in args[i].as_bytes()[1:]:
            if b == 114: window.reverse = True
            elif b == 117: window.unique = True
            else: raise Error("unsupported sort flag")
        i += 1
    _operand(plan, args, i, first)
    var stage = Stage(SORT)
    stage.slot = len(plan.windows)
    plan.windows.append(window^)
    plan.stages.append(stage^)
    plan.needs_finish = True


def lower(pipe: Pipeline) raises -> Plan:
    var plan = Plan()
    if pipe.input_path:
        ref source = pipe.commands[0].args[0]
        if source not in ("head", "tail", "cat", "wc", "grep", "rg", "cut", "tr", "uniq", "sort", "sed", "awk"):
            raise Error("unsupported input redirection")
        if Path(pipe.input_path).is_dir() or pipe.input_path.startswith("/dev/"):
            raise Error("unsupported input path")
        plan.file = pipe.input_path
    if len(pipe.commands) > 64:
        raise Error("pipeline too deep")
    for index in range(len(pipe.commands)):
        ref args = pipe.commands[index].args
        ref name = args[0]
        # Redirected commands consume a stream, just like downstream stages.
        var first = index == 0 and not pipe.input_path
        if first and name in ("test", "["):
            validate_predicate(args)
        elif first and name == ":":
            pass
        elif first and name == "seq":
            plan.sequence = Sequence(args)
        elif name == "awk":
            var opts = args.copy()
            if first:
                var script = 1
                if len(args) > 1 and args[1].startswith("-F"):
                    script = 3 if args[1] == "-F" else 2
                if len(args) > script + 1:
                    if "=" in args[len(args) - 1]: raise Error("awk assignment")
                    _operand(plan, args, script + 1, True)
                    _ = opts.pop()
                else:
                    plan.stdin = True
            var stage = Stage(AWK)
            stage.slot = len(plan.awk)
            var op = AwkOp(opts)
            stage.limit = op.last_input()
            plan.awk.append(op^)
            plan.stages.append(stage^)
        elif name == "head" or name == "tail":
            var s = Stage(HEAD if name == "head" else TAIL)
            var i = 1
            if len(args) > 2 and args[1] == "-n":
                if name == "tail" and args[2].startswith("+"):
                    s.op = SKIP
                    s.limit = max(1, _count(StringSlice(unsafe_from_utf8=args[2].as_bytes()[1:])))
                else:
                    s.limit = _count(args[2])
                i = 3
            elif len(args) > 1 and args[1].startswith("-n"):
                s.limit = _count(StringSlice(unsafe_from_utf8=args[1].as_bytes()[2:]))
                i = 2
            elif len(args) > 1 and args[1].startswith("-"):
                s.limit = _count(StringSlice(unsafe_from_utf8=args[1].as_bytes()[1:]))
                i = 2
            _operand(plan, args, i, first)
            if s.op == TAIL:
                s.slot = len(plan.windows)
                plan.windows.append(Window())
                plan.needs_finish = True
            plan.stages.append(s^)
        elif name == "sed":
            _sed(plan, args, first)
        elif name == "cut":
            var opts = args.copy()
            if first:
                try:
                    _ = CutOp(args)
                    plan.stdin = True
                except:
                    if len(args) < 3: raise Error("cut requires input")
                    _operand(plan, args, len(args) - 1, True)
                    _ = opts.pop()
            var stage = Stage(CUT)
            stage.slot = len(plan.cuts)
            plan.cuts.append(CutOp(opts))
            plan.stages.append(stage^)
        elif name == "tr":
            if first: plan.stdin = True
            var stage = Stage(TR)
            stage.slot = len(plan.translations)
            plan.translations.append(TrOp(args))
            plan.stages.append(stage^)
        elif name == "sort":
            _sort(plan, args, first)
        elif name == "uniq":
            if len(args) > 1 and args[1] in ("-c", "-d", "-u"):
                _operand(plan, args, 2, first)
                var group = Stage(GROUP)
                group.slot = Int(args[1].as_bytes()[1])
                plan.stages.append(group^)
                plan.needs_finish = True
            else:
                _operand(plan, args, 1, first)
                plan.stages.append(Stage(UNIQ))
        elif name == "grep" or name == "rg":
            _filter(plan, args, first, index + 1 == len(pipe.commands))
        elif name == "cat":
            if len(args) > 1 and args[1] in ("-n", "-b"):
                _operand(plan, args, 2, first)
                var stage = Stage(NUMBER)
                stage.pattern = args[1]
                plan.stages.append(stage^)
            else:
                _operand(plan, args, 1, first)
        elif name == "wc" and len(args) >= 2 and index + 1 == len(pipe.commands):
            if args[1] not in ("-l", "-c", "-w"):
                raise Error("unsupported wc option")
            _operand(plan, args, 2, first)
            var stage = Stage(COUNT)
            stage.pattern = args[1]
            plan.stages.append(stage^)
        elif first and supports_listing(args):
            if name == "ls" and len(args) > 1 and not args[len(args) - 1].startswith("-") and not Path(args[len(args) - 1]).is_dir():
                raise Error("ls file operand")
        elif first and name in ("basename", "dirname"):
            if len(args) < 2 or (name == "basename" and len(args) > 3):
                raise Error("unsupported path arguments")
            for arg in args:
                if arg.startswith("-") or arg.find("\n") >= 0:
                    raise Error("unsupported path option")
        elif first and name == "printf" and len(args) >= 2 and args[1] == "%s\\n":
            for arg in args:
                if arg.find("\n") >= 0: raise Error("multiline printf argument")
        elif first and name == "echo":
            if len(args) > 1 and args[1].startswith("-") and args[1] != "-n":
                raise Error("echo options")
            if len(args) > 2 and args[1] == "-n" and args[2].startswith("-"):
                raise Error("compound echo options")
            for arg in args:
                if arg.find("\n") >= 0: raise Error("multiline echo")
        elif first and (name == "true" or name == "false") and len(args) == 1:
            pass
        else:
            raise Error("external command")
    # An immediately following row window needs only one end of a sort.
    # Unique sorts must deduplicate before applying limits.
    for i in range(len(plan.stages) - 1):
        if plan.stages[i].op != SORT: continue
        ref window = plan.windows[plan.stages[i].slot]
        if window.unique: continue
        var op = plan.stages[i + 1].op
        if op == HEAD or op == TAIL:
            plan.stages[i].limit = plan.stages[i + 1].limit
            window.largest = window.reverse != (op == TAIL)
    return plan^
