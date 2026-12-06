package probe1

import "strconv"

var count int

func Ping(cur realm) int {
	count++
	return count
}

func Count() int { return count }

func Render(path string) string {
	return "# probe1\n\ncount: " + strconv.Itoa(count) + "\n"
}
