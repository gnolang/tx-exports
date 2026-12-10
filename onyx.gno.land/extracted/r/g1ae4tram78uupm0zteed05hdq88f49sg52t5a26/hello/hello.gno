package hello

import "strconv"

var counter int

func Inc(cur realm) int {
	counter++
	return counter
}

func Render(_ string) string {
	return "# hello probe\n\ncounter = " + strconv.Itoa(counter)
}
