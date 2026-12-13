// Package tavern is the demo ship for Tinker: a tiny realm a builder deploys
// twice, so the squad can read a real diff between versions.
package tavern

// Render shows the tavern's front door.
func Render(_ string) string {
	return "# The Gnome Tavern\n\nThe tavern is open.\n" + guestLine()
}

var guests int

// Visit signs the guest book.
func Visit(cur realm) {
	guests++
}

func guestLine() string {
	if guests == 1 {
		return "\n1 guest so far.\n"
	}
	return "\n" + itoa(guests) + " guests so far.\n"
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
