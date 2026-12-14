package counter2

import "strconv"

var n int

func Increment(cur realm) int {
	n++
	return n
}

func Render(path string) string {
	return "# counter2\n\nvalue: " + strconv.Itoa(n) + "\n"
}
