package stateprobe

var N int

func Increment(_ realm) int { N++; return N }
func Render(_ string) string { return "v1: " + itoa(N) }
func Value() int { return N }
func itoa(n int) string {
	if n == 0 { return "0" }
	s := ""
	neg := n < 0
	if neg { n = -n }
	for n > 0 { s = string(rune('0'+n%10)) + s; n /= 10 }
	if neg { s = "-" + s }
	return s
}
