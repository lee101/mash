from sed_ops import SedOp
from std.testing import assert_equal, assert_raises


def main() raises:
    var select = SedOp(" 2, 4p", True)
    assert_equal(select.last_input(), 4)
    assert_equal(select.copies(1), 0)
    var windows = SedOp("6,8p;1,3p;3p;3,4p", True)
    assert_equal(windows.last_input(), 8)
    assert_equal(windows.apply("abc", 3), String("abc\nabc\nabc\n"))
    assert_equal(SedOp("2p;4,$p;6p", True).last_input(), -1)
    assert_equal(select.apply("one", 1), String(""))
    assert_equal(select.apply("", 2), String("\n"))
    assert_equal(select.apply("four", 4), String("four\n"))
    assert_equal(select.apply("five", 5), String(""))
    assert_equal(SedOp("p", False).apply("hi", 1), String("hi\nhi\n"))
    assert_equal(SedOp("2,1d", False).copies(2), 0)
    assert_equal(SedOp("2,1d", False).copies(3), 1)
    assert_equal(SedOp("3,$d", False).copies(9000), 0)
    assert_equal(SedOp("2,$p", True).last_input(), -1)
    assert_equal(SedOp("s#abc#x#", False).apply("abcabc", 1), String("xabc\n"))
    assert_equal(SedOp("s|a||g", False).apply("aba", 1), String("b\n"))
    assert_equal(SedOp("s/aa/b/g", False).apply("aaa", 1), String("ba\n"))
    assert_equal(SedOp("s/\\./\\&/g", False).apply("a.b", 1), String("a&b\n"))
    assert_equal(SedOp("s/a\\/b/c/", False).apply("a/b", 1), String("c\n"))
    assert_equal(SedOp("s/é/Z/g", False).apply("éxé", 1), String("ZxZ\n"))
    assert_equal(SedOp("s/é/Z/", False).apply("文éxé", 1), String("文Zxé\n"))
    assert_equal(SedOp("2s/abc/d/g", False).copies(1), 1)
    assert_equal(SedOp("2s/abc/d/g", False).copies(2), -1)
    assert_equal(SedOp("s/x/y/", True).copies(1), 0)
    assert_equal(SedOp("/alpha/!d", False).apply("alpha", 1), String("alpha\n"))
    assert_equal(SedOp("/alpha/d", False).apply("alpha", 1), String(""))
    assert_equal(SedOp("1,3!p", True).last_input(), -1)
    var invalid: List[String] = [
        "", "0p", "0,4p", "1,", "2", "s/./x/", "s/a*/x/", "s/^a/x/",
        "s/a$/x/", "s/[abc]/x/", "s//x/", "s/a/&/", "s/a/b/e", "s/a/b/w x",
        "s/a/b/i", "s/a/b", "s/\\(a\\)/x/", "s/a/\\1/", "s/a/\\n/", "p;d",
        "//d", "/.*/d", "q", "p\nd", "w out", "e true",
    ]
    for script in invalid:
        with assert_raises():
            _ = SedOp(script, False)
