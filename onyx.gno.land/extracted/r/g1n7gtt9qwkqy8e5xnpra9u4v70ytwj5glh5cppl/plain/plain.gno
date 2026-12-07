package plain

import "strconv"

var count int

func GetCount() int {
	return count
}

func Render(path string) string {
	return "# Plain\n\nCount: " + strconv.Itoa(count) + "\n"
}
