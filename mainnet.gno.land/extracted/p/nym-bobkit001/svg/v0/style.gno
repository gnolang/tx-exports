package svg

// Colors that read on both gnoweb themes. Each series color keeps at least
// 3:1 contrast against the light page (#FFFFFF) and the dark page (#151515),
// the WCAG minimum for graphics; scripts/check_palette.py enforces it.
const (
	Teal   = "#2F8F7A"
	Blue   = "#3B82C4"
	Orange = "#D9773A"
	Purple = "#8B5CF6"
	Pink   = "#D4537E"
	Green  = "#5BA05B"
	Slate  = "#6E7C8C"
	Red    = "#D2553D"

	// Ink is the text color for labels and axes: the mid gray that gives the
	// most contrast it can on both pages at once (about 4.2:1 on each).
	Ink = "#7C7C7C"
	// Grid is the color of grid lines, drawn at reduced opacity.
	Grid = "#7C7C7C"
)

// Series is the default order of series colors.
var Series = []string{Teal, Blue, Orange, Purple, Pink, Green, Slate, Red}

// Color returns the i-th series color, cycling when there are more series
// than colors.
func Color(i int) string {
	if i < 0 {
		i = -i
	}
	return Series[i%len(Series)]
}

// Badge fills are darker, so white text on them keeps at least 4.5:1, the
// WCAG minimum for small text. The fill itself is read against the page, not
// the text, so it can be dark on the dark theme too.
const (
	BadgeNeutral = "#545454"
	BadgeSuccess = "#226C57"
	BadgeInfo    = "#2B6AA6"
	BadgeWarning = "#8A6508"
	BadgeCaution = "#B23F2A"
	BadgeTip     = "#6B3FD1"
	BadgeText    = "#FFFFFF"
)

// TextWidth estimates the rendered width of s in the system UI font at the
// given size. SVG text cannot be measured on chain, so widths come from a
// table measured in a browser (the system UI font at weight 700, the
// widest Bob uses) plus a 5% margin for other platforms' fonts. The
// estimate errs wide, so text never clips.
func TextWidth(s string, size float64) float64 {
	w := 0
	for _, r := range s {
		w += charWidth(r)
	}
	return float64(w) * size / 1000
}

// asciiWidths holds the widths of ' ' through '~' in thousandths of an em.
var asciiWidths = [95]int{
	225, 259, 496, 656, 685, 985, 679, 285, 349, 349, 563, 688, 257, 467, 257, 382,
	683, 410, 629, 651, 690, 630, 648, 578, 645, 648, 257, 259, 688, 688, 688, 596,
	1057, 749, 677, 762, 736, 638, 611, 773, 754, 272, 590, 719, 585, 939, 761, 785,
	663, 785, 683, 685, 667, 739, 741, 1047, 732, 724, 666, 349, 382, 349, 486, 499,
	310, 581, 628, 583, 628, 589, 390, 628, 614, 258, 258, 578, 258, 928, 614, 609,
	628, 628, 393, 546, 393, 614, 597, 859, 564, 597, 549, 461, 364, 461, 688,
}

func charWidth(r rune) int {
	switch {
	case r >= 32 && r < 127:
		return asciiWidths[r-32]
	case r == '…':
		return 771
	case r == '—' || r == '–':
		return 1000
	case r >= 0x1100 && (r <= 0x115f || (r >= 0x2e80 && r <= 0xa4cf) || (r >= 0xac00 && r <= 0xd7a3) || (r >= 0xf900 && r <= 0xfaff) || (r >= 0xfe30 && r <= 0xfe4f) || (r >= 0xff00 && r <= 0xff60) || r >= 0x1f300):
		// CJK, Hangul, fullwidth forms and emoji are about one em wide.
		return 1050
	case r < 32:
		return 0
	default:
		// Accented Latin, Greek, Cyrillic and the rest: a wide average.
		return 700
	}
}

// Truncate shortens s to fit within max pixels at the given size, ending it
// with an ellipsis when it had to cut.
func Truncate(s string, size, max float64) string {
	if TextWidth(s, size) <= max {
		return s
	}
	ell := TextWidth("…", size)
	w := 0.0
	rs := []rune(s)
	for i, r := range rs {
		cw := float64(charWidth(r)) * size / 1000
		if w+cw+ell > max {
			if i == 0 {
				return "…"
			}
			return string(rs[:i]) + "…"
		}
		w += cw
	}
	return s
}
