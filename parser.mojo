"""Fail-closed parser for literal arguments, pipelines and left-to-right lists."""


struct Command(Copyable, Movable):
    var args: List[String]

    def __init__(out self, var args: List[String]):
        self.args = args^


struct Pipeline(Copyable, Movable):
    var commands: List[Command]
    var connector: String
    var negate: Bool
    var input_path: String

    def __init__(out self, var commands: List[Command], var connector: String,
                 negate: Bool, var input_path: String):
        self.commands = commands^
        self.connector = connector^
        self.negate = negate
        self.input_path = input_path^


def parse(source: String) raises -> List[Pipeline]:
    """Parse the entire expression before allowing any command to run."""
    comptime SINGLE = UInt8(39)
    comptime DOUBLE = UInt8(34)
    comptime BACKSLASH = UInt8(92)
    comptime DOLLAR = UInt8(36)
    comptime BACKTICK = UInt8(96)
    comptime PIPE = UInt8(124)
    comptime AMP = UInt8(38)
    comptime SEMI = UInt8(59)
    var result = List[Pipeline]()
    var commands = List[Command]()
    var args = List[String]()
    var connector = String()
    var negate = False
    var prefix = False
    var input_path = String()
    var redirect = False
    var word = List[UInt8]()
    var started = False  # A quoted empty word is still an argument.
    var quote = UInt8(0)
    var data = source.as_bytes()
    var i = 0
    while i <= len(data):
        # The final synthetic space closes an unterminated *word*, not a quote.
        var c = data[i] if i < len(data) else UInt8(32)
        i += 1
        if c == 0:
            raise Error("NUL in command")
        if c == BACKSLASH and quote != SINGLE:
            if i == len(data) or data[i] == 0:
                raise Error("invalid escape")
            var escaped = data[i]
            i += 1
            if escaped == 10:
                # Leave split operators to Bash rather than changing their meaning.
                if i < len(data) and data[i] in (PIPE, AMP, SEMI, UInt8(60)):
                    raise Error("continued operator")
                continue
            if (
                quote == DOUBLE and escaped != DOLLAR and escaped != BACKTICK
                and escaped != DOUBLE and escaped != BACKSLASH
            ):
                word.append(BACKSLASH)
            word.append(escaped)
            started = True
            continue
        if quote != SINGLE and (c == DOLLAR or c == BACKTICK):
            raise Error("expansion requires Bash")
        if quote != 0:
            if c == quote:
                quote = 0
            else:
                word.append(c)
            continue
        if c == SINGLE or c == DOUBLE:
            quote = c
            started = True
            continue
        if not started and c == 35:
            while i < len(data) and data[i] != 10: i += 1
            continue
        if not started and c == 33 and not args and not commands and not redirect:
            if i == len(data) or (data[i] != 32 and data[i] != 9):
                raise Error("unsupported negation")
            prefix = True
            negate = not negate
            continue
        if c == 32 or c == 9 or c == PIPE or c == AMP or c == SEMI or c == 10 or c == 60:
            if started:
                if c == 60:
                    var digits = True
                    for b in word:
                        if b < 48 or b > 57: digits = False
                    if digits: raise Error("file descriptor redirection")
                # Only ASCII syntax is removed, preserving UTF-8 boundaries.
                if redirect:
                    input_path = String(unsafe_from_utf8=word^)
                    if not input_path: raise Error("empty input path")
                    redirect = False
                else:
                    args.append(String(unsafe_from_utf8=word^))
                word = List[UInt8]()
                started = False
            if c == 32 or c == 9:
                continue
            if redirect: raise Error("missing input path")
            if c == 60:
                if commands or input_path or (i < len(data) and data[i] in (UInt8(60), AMP, UInt8(62))):
                    raise Error("unsupported redirection")
                redirect = True
                continue
            if c == 10 and not args and (commands or (not prefix and not input_path)):
                continue
            if not args:
                raise Error("missing command before operator")
            commands.append(Command(args^))
            args = List[String]()
            if c == PIPE and (i == len(data) or data[i] != PIPE):
                continue
            result.append(Pipeline(commands^, connector^, negate, input_path^))
            commands = List[Command]()
            input_path = String()
            negate = False
            prefix = False
            if c == SEMI or c == 10:
                connector = ";"
            elif i < len(data) and data[i] == c:
                connector = "&&" if c == AMP else "||"
                i += 1
            else:
                raise Error("background command requires Bash")
            continue
        # A standalone opening bracket is the test builtin, not a glob.
        var bracket = c == 91 and not started and not args and i < len(data) and (data[i] == 32 or data[i] == 9)
        if (
            (not args and c == 61)
            or c == 13 or c == 40 or c == 41 or c == 42
            or c == 62 or c == 63 or (c == 91 and not bracket) or c == 123
            or c == 125 or c == 126
        ):
            raise Error("unsupported shell syntax")
        started = True
        word.append(c)
    if quote != 0:
        raise Error("unterminated quote")
    if redirect: raise Error("missing input path")
    if args:
        commands.append(Command(args^))
        result.append(Pipeline(commands^, connector^, negate, input_path^))
    elif commands or input_path or prefix or connector != ";":
        raise Error("missing command")
    return result^
