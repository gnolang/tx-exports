package cube

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

var colors = map[byte]string{
	'U': "#f5f5f5", 'R': "#d62828", 'F': "#2a9d3f",
	'D': "#ffd60a", 'L': "#f77f00", 'B': "#1d4ed8",
}

// net offsets (in cells) of each face in the unfolded cross:
//
//	   U
//	L  F  R  B
//	   D
var offsets = map[byte][2]int{
	'U': {3, 0}, 'L': {0, 3}, 'F': {3, 3}, 'R': {6, 3}, 'B': {9, 3}, 'D': {3, 6},
}

// SVG draws the state as an unfolded net.
func SVG(state string, cell int) string {
	var sb strings.Builder
	w, h := 12*cell+4, 9*cell+4
	sb.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">`, w, h, w, h))
	for fi := 0; fi < 6; fi++ {
		f := faces[fi]
		off := offsets[f]
		for i := 0; i < 9; i++ {
			x := (off[0]+i%3)*cell + 2
			y := (off[1]+i/3)*cell + 2
			sb.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="%s" stroke="#111" stroke-width="2"/>`,
				x, y, cell, cell, colors[state[fi*9+i]]))
		}
	}
	sb.WriteString("</svg>")
	return sb.String()
}
