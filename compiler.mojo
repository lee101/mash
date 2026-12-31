"""Lower literal shell ASTs to fused line operators before any execution."""
from std.pathlib import Path
from parser import Pipeline
from listing import supports_listing

comptime HEAD = 1
comptime FILTER = 2
comptime COUNT = 3


struct Stage(Copyable, Movable):
    var op: Int
    var limit: Int
    var pattern: String
    var fold: Bool
    var invert: Bool
    var number: Bool
    var quiet: Bool
    var count_only: Bool
    var seen: Int
    var matched: Int

    def __init__(out self, op: Int):
        self.op = op
        self.limit = 10 if op == HEAD else -1
        self.pattern = String()
        self.fold = False
        self.invert = False
        self.number = False
        self.quiet = False
        self.count_only = False
        self.seen = 0
        self.matched = 0


struct Plan(Copyable, Movable):
    var file: String
    var stages: List[Stage]
    var stop: Bool

    def __init__(out self):
        self.file = String()
        self.stages = List[Stage]()
        self.stop = False


def _operand(mut plan: Plan, args: List[String], i: Int, first: Bool) raises:
    if not first and i == len(args):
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
    var i = 1
    while i < len(args) and args[i].startswith("-") and args[i] != "-":
        if args[i] == "--":
            i += 1
            break
        if args[i] == "-m" and i + 1 < len(args):
            stage.limit = _count(args[i + 1])
            i += 2
            continue
        if args[i].startswith("-m"):
            stage.limit = _count(StringSlice(unsafe_from_utf8=args[i].as_bytes()[2:]))
            i += 1
            continue
        for b in args[i].as_bytes()[1:]:
            if b == 70: fixed = True
            elif b == 99 and last: stage.count_only = True
            elif b == 113 and last: stage.quiet = True
            elif b == 105: stage.fold = True
            elif b == 110: stage.number = True
            elif b == 118: stage.invert = True
            else: raise Error("unsupported search option")
        i += 1
    if i == len(args) or args[i].find("\n") >= 0:
        raise Error("expected single pattern")
    if not fixed:
        for c in ".*+?[](){}^$|\\".as_bytes():
            for b in args[i].as_bytes():
                if c == b: raise Error("regex requires external search")
    stage.pattern = args[i]
    _operand(plan, args, i + 1, first)
    plan.stages.append(stage^)


def lower(pipe: Pipeline) raises -> Plan:
    var plan = Plan()
    if len(pipe.commands) > 64:
        raise Error("pipeline too deep")
    for index in range(len(pipe.commands)):
        ref args = pipe.commands[index].args
        ref name = args[0]
        var first = index == 0
        if name == "head":
            var s = Stage(HEAD)
            var i = 1
            if len(args) > 2 and args[1] == "-n":
                s.limit = _count(args[2])
                i = 3
            elif len(args) > 1 and args[1].startswith("-"):
                s.limit = _count(StringSlice(unsafe_from_utf8=args[1].as_bytes()[1:]))
                i = 2
            _operand(plan, args, i, first)
            plan.stages.append(s^)
        elif name == "grep" or name == "rg":
            _filter(plan, args, first, index + 1 == len(pipe.commands))
        elif name == "cat":
            _operand(plan, args, 1, first)
        elif not first and name == "wc" and len(args) == 2 and args[1] == "-l" and index + 1 == len(pipe.commands):
            plan.stages.append(Stage(COUNT))
        elif first and supports_listing(args):
            if name == "ls" and len(args) > 1 and not args[len(args) - 1].startswith("-") and not Path(args[len(args) - 1]).is_dir():
                raise Error("ls file operand")
        elif first and name == "echo":
            if len(args) > 1 and args[1].startswith("-"):
                raise Error("echo options")
            for arg in args:
                if arg.find("\n") >= 0: raise Error("multiline echo")
        elif first and (name == "true" or name == "false") and len(args) == 1:
            pass
        else:
            raise Error("external command")
    return plan^
