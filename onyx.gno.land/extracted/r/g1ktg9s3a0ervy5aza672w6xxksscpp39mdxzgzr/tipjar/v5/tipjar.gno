// Package tipjar is the package the dev-loop demo deploys: a counter of tips.
package tipjar

import "strconv"

var tips int

// Tip adds n tips (1 to 100) and returns the total.
func Tip(cur realm, n int) int {
	if n < 1 || n > 100 {
		panic("tipjar: n must be 1..100, got " + strconv.Itoa(n))
	}
	tips += n
	return tips
}

func Render(path string) string {
	return "# Tip jar\n\nTips: " + strconv.Itoa(tips) + "\n"
}
