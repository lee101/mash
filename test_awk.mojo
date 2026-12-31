from std.testing import assert_equal, assert_raises
from awk_ops import AwkOp


def main() raises:
    var projection = AwkOp(["awk", "{print NR,NF,$1,$2,$NF,$9}"])
    assert_equal(projection.apply("  one\t two   三 ", 4), String("4 3 one two 三 \n"))
    assert_equal(projection.apply("", 5), String("5 0    \n"))
    assert_equal(AwkOp(["awk", "-F:", "{print $2,$NF,NF}"]).apply("a::b:", 1), String("  4\n"))
    assert_equal(AwkOp(["awk", "-F", ",", "{ print $3,$1; }"]).apply("a,b,c", 1), String("c a\n"))
    assert_equal(AwkOp(["awk", "-F\\t", "{print NF}"]).apply("a\t\tb", 1), String("3\n"))
    assert_equal(AwkOp(["awk", "NF"]).apply("  ", 1), String(""))
    assert_equal(AwkOp(["awk", "NF >= 2 { print $0 }"]).apply("a  b ", 1), String("a  b \n"))
    assert_equal(AwkOp(["awk", "NR==1"]).apply("a", 2), String(""))
    assert_equal(AwkOp(["awk", "NR>1 {print}"]).apply("a", 2), String("a\n"))
    var bad: List[String] = ["", "{print $}", "{print $NR}", "{print NF,}", "{printNR}",
                             "{print $1 + $2}", "{print $1 > x}", "NR=1", "BEGIN{print}",
                             "{system(x)}", "{print $1}{print $2}", "{print $-1}"]
    for s in bad:
        with assert_raises():
            _ = AwkOp(["awk", s])
    with assert_raises():
        _ = AwkOp(["awk", "-F[,:]", "{print $1}"])
