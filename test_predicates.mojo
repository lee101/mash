from std.testing import assert_equal, assert_raises
from predicates import predicate, validate_predicate


def check(args: List[String], expected: Bool) raises:
    validate_predicate(args)
    assert_equal(predicate(args), expected)


def reject(args: List[String]) raises:
    with assert_raises():
        validate_predicate(args)


def main() raises:
    check(["test"], False)
    check(["[", "]"], False)
    check(["test", "!"], True)
    check(["test", "!", ""], True)
    check(["test", "!", "-n", ""], True)
    check(["[", "-z", "", "]"], True)
    check(["[", "!", "-z", "", "]"], False)
    check(["test", "!", "=", "!"], True)
    check(["test", "hello", "==", "hello"], True)
    check(["[", "alpha", "!=", "beta", "]"], True)
    check(["test", "alpha", ">", "beta"], False)
    check(["test", "-d", "."], True)
    check(["test", "-e", ""], False)
    check(["test", "-e", "test_predicates.mojo"], True)
    check(["test", "-f", "test_predicates.mojo"], True)
    check(["test", "-f", "test_predicates.mojo/"], False)
    check(["test", "-s", "test_predicates.mojo"], True)
    check(["test", "-d", "test_predicates.mojo"], False)
    check(["test", "-e", "test_predicates.mojo/missing"], False)
    check(["test", "-9223372036854775808", "-lt", "9223372036854775807"], True)
    check(["[", "0010", "-eq", "+10", "]"], True)
    check(["test", "-0", "-ne", "0"], False)
    check(["test", "1", "-gt", "-1"], True)
    check(["test", "1", "-le", "-1"], False)
    check(["test", "1", "-ge", "1"], True)
    reject(["[", "-e", "."])
    reject(["test", "-x", "."])
    reject(["test", "1", "-eq", ""])
    reject(["test", "1", "-eq", "0x1"])
    reject(["test", "9223372036854775808", "-eq", "1"])
    reject(["test", "-9223372036854775809", "-eq", "1"])
    reject(["test", "a", "-a", "b"])
    reject(["test", "-n", "x", "-o", "-z", "y"])
