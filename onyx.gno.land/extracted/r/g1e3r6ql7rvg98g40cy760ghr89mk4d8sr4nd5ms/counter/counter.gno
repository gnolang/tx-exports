package counter

import "strconv"

var count int

func Increment(_ realm) int {
	count++
	return count
}

func Render(_ string) string {
	return "# Counter\n\nCount: " + strconv.Itoa(count)
}
