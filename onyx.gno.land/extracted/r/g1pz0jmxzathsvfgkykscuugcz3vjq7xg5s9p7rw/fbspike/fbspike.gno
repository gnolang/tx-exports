package fbspike

var visits int

func Visit(cur realm) { visits++ }

func Render(_ string) string {
	return "# Foul Brew spike\n\nVisits: " + itoa(visits)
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
