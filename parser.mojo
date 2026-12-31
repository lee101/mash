"""Fail-closed parser for literal arguments, pipelines and left-to-right lists."""


struct Command(Copyable, Movable):
    var args: List[String]

    def __init__(out self, var args: List[String]):
        self.args = args^


struct Pipeline(Copyable, Movable):
    var commands: List[Command]
    var connector: String

    def __init__(out self, var commands: List[Command], var connector: String):
        self.commands = commands^
        self.connector = connector^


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
                # A continuation can also join parts of a shell operator.
                raise Error("line continuation requires Bash")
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
        if c == 32 or c == 9 or c == PIPE or c == AMP or c == SEMI:
            if started:
                # Only ASCII syntax is removed, preserving UTF-8 boundaries.
                args.append(String(unsafe_from_utf8=word^))
                word = List[UInt8]()
                started = False
            if c == 32 or c == 9:
                continue
            if not args:
                raise Error("missing command before operator")
            commands.append(Command(args^))
            args = List[String]()
            if c == PIPE and (i == len(data) or data[i] != PIPE):
                continue
            result.append(Pipeline(commands^, connector^))
            commands = List[Command]()
            if c == SEMI:
                connector = ";"
            elif i < len(data) and data[i] == c:
                connector = "&&" if c == AMP else "||"
                i += 1
            else:
                raise Error("background command requires Bash")
            continue
        # Comments, history/negation, assignments, grouping, globs, redirects,
        # tilde and brace expansion. Treat doubtful cases as a whole-list miss.
        if (
            (not started and (c == 35 or c == 33))
            or (not args and c == 61)
            or c == 10 or c == 13 or c == 40 or c == 41 or c == 42
            or c == 60 or c == 62 or c == 63 or c == 91 or c == 123
            or c == 125 or c == 126
        ):
            raise Error("unsupported shell syntax")
        started = True
        word.append(c)
    if quote != 0:
        raise Error("unterminated quote")
    if args:
        commands.append(Command(args^))
        result.append(Pipeline(commands^, connector^))
    elif commands or connector != ";":
        raise Error("missing command")
    return result^
