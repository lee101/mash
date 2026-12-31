from sequence import Sequence
from std.testing import assert_equal, assert_raises


def check(args: List[String], expected: List[String]) raises:
    var seq = Sequence(args)
    assert_equal(seq.count, len(expected))
    for i in range(seq.count):
        assert_equal(seq.row(i), expected[i])


def main() raises:
    check(["seq", "3"], ["1", "2", "3"])
    check(["seq", "0"], [])
    check(["seq", "3", "1"], [])
    check(["seq", "0", "-1", "1"], [])
    check(["seq", "9", "-2", "9"], ["9"])
    check(["seq", "5", "-3", "-3"], ["5", "2", "-1"])
    check(["seq", "-w", "1", "2", "10"], ["01", "03", "05", "07", "09"])
    check(["seq", "--equal-width", "--", "+003"], ["001", "002", "003"])
    check(["seq", "-w", "001", "-1", "-2"], ["001", "000", "-01", "-02"])
    check(["seq", "-w", "8", "0001", "9"], ["8", "9"])
    check(["seq", "001", "002"], ["1", "2"])
    var huge = Sequence(["seq", "-999999999999999", "999999999999999"])
    assert_equal(huge.count, 1999999999999999)
    assert_equal(huge.row(huge.count - 1), String("999999999999999"))
    var bad: List[String] = ["", "+", "-", "-0", "-w", "1.2", "2e4", "1000000000000000"]
    for invalid in bad:
        with assert_raises():
            _ = Sequence(["seq", invalid])
    with assert_raises():
        _ = Sequence(["seq", "1", "0", "3"])
    with assert_raises():
        _ = Sequence(["seq", "1", "2", "3", "4"])
