from std.testing import assert_equal
from parser import parse


def reject(source: String) raises:
    try:
        _ = parse(source)
    except:
        return
    raise Error("expected fallback: " + source)


def main() raises:
    var plan = parse("ls|head -20&&pwd || rg 'a|b' file; true;\t")
    assert_equal(len(plan), 4)
    assert_equal(plan[0].connector, "")
    assert_equal(len(plan[0].commands), 2)
    assert_equal(plan[0].commands[1].args[1], "-20")
    assert_equal(plan[1].connector, "&&")
    assert_equal(plan[2].connector, "||")
    assert_equal(plan[2].commands[0].args[1], "a|b")
    assert_equal(plan[3].connector, ";")

    var quoted = parse("rg 'a''b'\" c\" '' \"\" x\\ y \\| \\; '#*?$' \"\\q\\$\\\"\" a#b")
    ref args = quoted[0].commands[0].args
    assert_equal(len(args), 10)
    assert_equal(args[1], "ab c")
    assert_equal(args[2], "")
    assert_equal(args[3], "")
    assert_equal(args[4], "x y")
    assert_equal(args[5], "|")
    assert_equal(args[6], ";")
    assert_equal(args[7], "#*?$")
    assert_equal(args[8], "\\q$\"")
    assert_equal(args[9], "a#b")

    reject("")
    reject(" ;")
    reject("ls|")
    reject("ls && ")
    reject("ls || | pwd")
    reject("ls & pwd")
    reject("ls |& pwd")
    reject("ls;;pwd")
    reject("ls && pwd >file")
    reject("ls $(pwd)")
    reject("rg \"$HOME\"")
    reject("ls *")
    reject("ls [ab]")
    reject("ls # pwd")
    reject("ls 'oops")
    reject("ls \"oops")
    reject("ls \\")
    reject("ls\npwd")
    reject("VAR=x pwd")
    print("parser tests passed")
