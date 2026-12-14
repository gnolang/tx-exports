package score

import (
	"gno.land/p/nt/svg/v0"
)

// Palettes for a gnome's hat and robe; the address hash picks one of each,
// so every player's gnome looks a little different.
var (
	hatColors  = []string{"#c0392b", "#2e86c1", "#28b463", "#8e44ad", "#d68910", "#17a589", "#cb4335", "#2c3e50"}
	robeColors = []string{"#5d6d7e", "#7d6608", "#1d8348", "#6c3483", "#1f618d", "#784212"}
)

// Gnome draws a player's gnome. seed (normally the address) picks the
// colours; the level grows the hat and adds a lantern (level 3+), a star
// (level 5+) and a golden robe trim (level 7+).
func Gnome(seed string, level int) *svg.Canvas {
	h := hash(seed)
	hat := hatColors[h%uint32(len(hatColors))]
	robe := robeColors[(h/7)%uint32(len(robeColors))]
	if level < 1 {
		level = 1
	}
	if level > MaxLevel {
		level = MaxLevel
	}

	c := svg.NewCanvas(120, 140).WithViewBox(0, 0, 120, 140)
	c.Append(svg.NewCircle(60, 76, 58, "#f4ecd8"))
	// robe
	c.Append(svg.NewPolygon("30,134 60,78 90,134", robe))
	if level >= 7 {
		c.Append(svg.NewPolygon("30,134 36,122 84,122 90,134", "#d4ac0d"))
	}
	// face and beard
	c.Append(svg.NewCircle(60, 74, 15, "#f5cba7"))
	c.Append(svg.NewPolygon("45,76 60,112 75,76", "#fdfefe"))
	c.Append(svg.NewCircle(54, 71, 2, "#1b2631"))
	c.Append(svg.NewCircle(66, 71, 2, "#1b2631"))
	c.Append(svg.NewCircle(60, 77, 4, "#e59866"))
	// hat: taller with every level
	tip := 54 - 5*level
	c.Append(svg.NewPolygon("42,66 60,"+itoa(tip)+" 78,66", hat))
	c.Append(svg.NewRectangle(40, 63, 40, 5, hat))
	if level >= 5 {
		c.Append(svg.NewCircle(60, tip, 5, "#f7dc6f"))
	}
	// lantern
	if level >= 3 {
		c.Append(svg.NewRectangle(96, 92, 2, 14, "#566573"))
		c.Append(svg.NewRectangle(91, 104, 12, 14, "#566573"))
		c.Append(svg.NewCircle(97, 111, 4, "#f9e79f"))
	}
	return c
}

// hash is FNV-1a, enough to pick colours.
func hash(s string) uint32 {
	h := uint32(2166136261)
	for i := 0; i < len(s); i++ {
		h ^= uint32(s[i])
		h *= 16777619
	}
	return h
}

// itoa formats an int (this package avoids importing strconv).
func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	if neg {
		b = append([]byte{'-'}, b...)
	}
	return string(b)
}
