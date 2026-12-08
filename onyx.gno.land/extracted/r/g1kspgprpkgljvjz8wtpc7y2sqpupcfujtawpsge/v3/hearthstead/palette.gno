package hearthstead

import "strconv"

func baseColorMap() map[byte]string {
	return map[byte]string{
		't': "#43a047", 'T': "#2f7d32", 'l': "#66bb6a",
		'b': "#6d4c41", 'B': "#4e342e", 'k': "#a0703c", 'K': "#7a5230", 'j': "#c08a50",
		'r': "#9e9e9e", 'R': "#757575", 'q': "#bdbdbd", 's': "#b0b7bf", 'S': "#8a929b", 'z': "#d0d5da",
		'W': "#2b6cb0", 'w': "#5aa9ef",
		'o': "#d9b45a", 'O': "#a8833a", 'p': "#e8c97a",
		'n': "#4a6b8a", 'x': "#5d4037", 'e': "#ffffff", 'a': "#2b2b2b", 'c': "#d64541",
		'm': "#f2c14e", 'f': "#8d6e43", 'F': "#6d4c33", 'u': "#c9d45c", 'U': "#9fbf3a",
		'g': "#e67e22", 'G': "#b85614", 'v': "#ab47bc", 'd': "#5c4028", 'D': "#3e2a18",
		'H': "#5d4037", 'E': "#f1c27d", 'i': "#3f7fbf", 'J': "#3e4a6b",
	}
}

const litWindow = "#ffd76a"

// paletteFor builds the palette for an era, season and time of day.
func paletteFor(era, season int, night bool) map[byte]string {
	pal := baseColorMap()
	switch era {
	case 1:
		pal['o'], pal['O'], pal['p'] = "#d9b45a", "#a8833a", "#e8c97a"
	case 2:
		pal['o'], pal['O'], pal['p'] = "#c0392b", "#8e2a20", "#d9584a"
	case 3:
		pal['o'], pal['O'], pal['p'] = "#5d6d7e", "#3e4a56", "#7f8c9a"
	case 4:
		pal['o'], pal['O'], pal['p'] = "#3b4b75", "#253152", "#f2c14e"
	}
	switch season {
	case Spring:
		pal['t'], pal['T'], pal['l'], pal['u'], pal['U'] = "#55b84a", "#2f8a32", "#8fd96f", "#b9e07a", "#8cc63f"
	case Autumn:
		pal['t'], pal['T'], pal['l'], pal['u'], pal['U'] = "#e08e2b", "#b5651d", "#f2b04a", "#e0b94a", "#c9962a"
	case Winter:
		pal['t'], pal['T'], pal['l'], pal['u'], pal['U'] = "#dfe9ee", "#9fb4bf", "#ffffff", "#e8eef2", "#c7d3da"
	}
	if night {
		for k, v := range pal {
			pal[k] = shade(v)
		}
		pal['n'] = litWindow
	}
	return pal
}

// shade darkens a #rrggbb colour and tints it blue, for night.
func shade(hex string) string {
	if len(hex) != 7 || hex[0] != '#' {
		return hex
	}
	const digits = "0123456789abcdef"
	r64, _ := strconv.ParseUint(hex[1:3], 16, 8)
	g64, _ := strconv.ParseUint(hex[3:5], 16, 8)
	b64, _ := strconv.ParseUint(hex[5:7], 16, 8)
	r := int(r64) * 45 / 100
	g := int(g64) * 50 / 100
	b := int(b64)*60/100 + 30
	if b > 255 {
		b = 255
	}
	return string([]byte{'#', digits[r/16], digits[r%16], digits[g/16], digits[g%16], digits[b/16], digits[b%16]})
}
