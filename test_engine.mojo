from std.testing import assert_equal, assert_raises
from engine import Program


def main() raises:
    with assert_raises():
        _ = Program("echo should-not-run; sort data")
    var plan = Program("echo word | head -1 | grep -q word && true")
    var miss = Program("echo test | grep -q missing")
    var none = Program("echo data | head -0 | grep -q data")
    for _ in range(100):
        assert_equal(plan.run(), 0)
        assert_equal(plan.plans[0].stages[0].seen, 1)
        assert_equal(plan.plans[0].stages[1].matched, 1)
        assert_equal(miss.run(), 1)
        assert_equal(none.run(), 1)
