package hello

var count int

func Bump(cur realm) int {
	count++
	return count
}

func Render(path string) string {
	return "# hello\n\ncount: " + itoa(count)
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
