package probec

import "strconv"

func six(n int64) (uint64, string, string, string, int64, int64) {
	return uint64(n), "l", "a", "b", n + 1, n + 2
}

func label(kind string) string {
	switch kind {
	case "out":
		return "zap out"
	case "rebalance":
		return "rebalance"
	}
	return "zap in"
}

func Render(string) string {
	id, l, a, b, r0, r1 := six(3)
	return strconv.FormatUint(id, 10) + l + a + b + strconv.FormatInt(r0+r1, 10) + label("out")
}
