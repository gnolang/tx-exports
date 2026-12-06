package probe4

import "strconv"

var count int

func Ping(cur realm) int {
	count++
	return count
}

func Count() int { return count }

func Render(path string) string { return "probe4 count: " + strconv.Itoa(count) }
