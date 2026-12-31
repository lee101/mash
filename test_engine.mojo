from std.testing import assert_equal, assert_raises
from engine import Program
from counts import count_block, scalar_words


def test_counts() raises:
    var data = List[UInt8](length=32771, fill=10)
    var previous = UInt8(32)
    assert_equal(count_block[False](data[:], previous), len(data))
    for i in range(len(data)):
        if i % 3 != 0: data[i] = 97
    for split in range(130):
        previous = 32
        var first = count_block[True](data[:split], previous)
        assert_equal(first + count_block[True](data[split:], previous), 10924)
    for i in range(256):
        data[i] = UInt8(i)
    var state = UInt8(32)
    previous = 32
    assert_equal(count_block[True](data[:], previous), scalar_words(data[:], state))


def main() raises:
    test_counts()
    with assert_raises():
        _ = Program("echo should-not-run; sort -n data")
    with assert_raises():
        _ = Program("cat | head -1")
    with assert_raises():
        _ = Program("head -1; cat", allow_stdin=True)
    var series = Program("! test -d test_engine.mojo && seq 1000000000 | tail -2 | awk 'NR==2 {print $1}' | grep -qx 1000000000")
    var grouped = Program("printf '%s\\n' b a a b a | sort -r | uniq -c | head -1 | grep -q '2 b'")
    var context = Program("seq 10 | rg -nA1 '^2$|^7$' | grep -qx '8-8'")
    var plan = Program("echo word | head -1 | grep -q word && true")
    var miss = Program("echo test | grep -q missing")
    var none = Program("echo data | head -0 | grep -q data")
    var edits = Program("echo x:y | cut -d: -f2 | tr y z | sed s/z/a/ | uniq | tail -2 | grep -q a")
    for _ in range(100):
        assert_equal(context.run(), 0)
        assert_equal(context.plans[0].stages[0].matched, 2)
        assert_equal(plan.run(), 0)
        assert_equal(plan.plans[0].stages[0].seen, 1)
        assert_equal(plan.plans[0].stages[1].matched, 1)
        assert_equal(miss.run(), 1)
        assert_equal(none.run(), 1)
        assert_equal(edits.run(), 0)
        assert_equal(edits.plans[0].stages[5].seen, 1)
        assert_equal(grouped.run(), 0)
        assert_equal(grouped.pipeline_status(), String("0 0 0 0 0"))
        assert_equal(series.run(), 0)
