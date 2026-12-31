from std.os import mkdir, rmdir
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from listing import listing, supports_listing


def main() raises:
    assert_false(supports_listing(["ls", "-l"]))
    assert_false(supports_listing(["ls", "one", "two"]))
    assert_true(supports_listing(["ls", "-A1", "--", "-dir"]))
    assert_true(listing(["pwd"], -1).startswith("/"))
    assert_equal(listing(["pwd"], 0), String(""))
    var path = String(".mash-listing-test")
    mkdir(path, 0o700)
    var names: List[String] = ["z", ".h", "c", "g", "e", "B", "d", "f", "A", "x"]
    var created = 0
    try:
        assert_equal(listing(["ls", path], -1), String(""))
        for name in names:
            mkdir(path + "/" + name, 0o700)
            created += 1
        var expected = String("A\nB\nc\nd\ne\nf\ng\nx\nz\n")
        assert_equal(listing(["ls", path], -1), expected)
        assert_equal(listing(["ls", path], 1), String("A\n"))
        assert_equal(listing(["ls", path], 3), String("A\nB\nc\n"))
        assert_equal(listing(["ls", path], 10), expected)
        assert_equal(listing(["ls", "-A", path], -1), ".h\n" + expected)
        assert_equal(listing(["ls", "-a", path], -1), ".\n..\n.h\n" + expected)
    finally:
        for i in range(created):
            rmdir(path + "/" + names[i])
        rmdir(path)
    with assert_raises():
        _ = listing(["ls", path], -1)
