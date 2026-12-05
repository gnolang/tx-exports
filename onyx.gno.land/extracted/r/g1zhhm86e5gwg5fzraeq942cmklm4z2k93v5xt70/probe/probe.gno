package probe

import "strconv"

var count int

// Increment is deliberately public. A stale observation cannot overwrite a
// newer count. The caller must read the counter again before retrying.
func Increment(_ realm, expected int) int {
	if expected != count {
		panic("stale counter")
	}
	if count >= 2147483647 {
		panic("counter limit")
	}
	count++
	return count
}

// Render returns a decimal integer for both gnoweb and the read-only client.
func Render(_ string) string {
	return strconv.Itoa(count)
}
