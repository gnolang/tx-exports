package counter

import "strconv"

var n int

func Increment(cur realm) int {
	n++
	return n
}

func Render(path string) string {
	return "# counter\n\n value: " + strconv.Itoa(n) + "\n"
}
