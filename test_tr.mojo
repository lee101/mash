from std.testing import assert_equal, assert_raises
from tr_ops import TrOp


def main() raises:
    var upper = TrOp(["tr", "a-z", "A-Z"])
    var lower = TrOp(["tr", "[:upper:]", "[:lower:]"])
    for i in range(131):
        var padding = String("!") * i
        var a = padding + "abc xyz 012_é`{"
        var b = padding + "ABC XYZ 012_é`{"
        assert_equal(upper.apply(a), b)
        assert_equal(lower.apply(b), a)
    assert_equal(upper.apply(""), String(""))
    assert_equal(TrOp(["tr", "-d", "[:digit:]"]).apply("1A23"), String("A"))
    assert_equal(TrOp(["tr", "-d", "\\r"]).apply("ab\r"), String("ab"))
    assert_equal(TrOp(["tr", "-s", " "]).apply("a  b"), String("a b"))
    assert_equal(TrOp(["tr", "-s", "[:blank:]", " "]).apply("a \tb"), String("a b"))
    assert_equal(TrOp(["tr", "abc", "xy"]).apply("abcd"), String("xyyd"))
    assert_equal(TrOp(["tr", "--", "-_", "."]).apply("a-b_c"), String("a.b.c"))
    with assert_raises():
        _ = TrOp(["tr", "-d", "\\n"])
    with assert_raises():
        _ = TrOp(["tr", "-s", "[:space:]"])
    with assert_raises():
        _ = TrOp(["tr", "a", "\n"])
    with assert_raises():
        _ = TrOp(["tr", "-d", "\t-\r"])
    with assert_raises():
        _ = TrOp(["tr", "-c", "a", "b"])
    with assert_raises():
        _ = TrOp(["tr", "é", "e"])
    with assert_raises():
        _ = TrOp(["tr", "abc"])
