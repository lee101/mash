from std.testing import assert_equal, assert_raises
from cut_ops import CutOp


def check(args: List[String], line: String, expected: String) raises:
    var op = CutOp(args)
    assert_equal(op.apply(line), expected)


def reject(args: List[String]) raises:
    with assert_raises():
        _ = CutOp(args)


def main() raises:
    check(["cut", "-d:", "-f2"], "a:b:c", "b\n")
    check(["cut", "-d", ":", "-f", "3,1,1"], "a:b:c", "a:c\n")
    check(["cut", "-f1,3-4,4-"], "a\tb\tc\td\te", "a\tc\td\te\n")
    check(["cut", "-f-2", "-d,"], ",,3", ",\n")
    check(["cut", "-f2-", "-d,"], "1,2,", "2,\n")
    check(["cut", "-f2", "-d,"], "plain", "plain\n")
    check(["cut", "-f2", "-d,", "-s"], "plain", "")
    check(["cut", "-s", "-f3", "-d,"], "a,b", "\n")
    check(["cut", "-d:", "-f1,3"], "été:two:三", "été:三\n")
    check(["cut", "-b1,4-6,5-8,3"], "abcdefg", "acdefg\n")
    check(["cut", "-c", "4-"], "abc", "\n")
    check(["cut", "-b1-2"], "éa", "é\n")
    with assert_raises():
        _ = CutOp(["cut", "-b1"]).apply("éa")
    reject(["cut"])
    reject(["cut", "-d", "::", "-f2"])
    reject(["cut", "-d:", "-b2"])
    reject(["cut", "-s", "-c2"])
    reject(["cut", "-f2", "-b1"])
    reject(["cut", "-f0"])
    reject(["cut", "-f1,"])
    reject(["cut", "-f-"])
    reject(["cut", "-f4-1"])
    reject(["cut", "-f1--2"])
    reject(["cut", "-f9223372036854775808"])
    reject(["cut", "-f1", "extra"])
    reject(["cut", "-f"])
    reject(["cut", "--complement", "-f1"])
