package dilemma

import "strconv"

func Percent(bp int) string {
	whole := bp / 100
	frac := bp % 100
	f := strconv.Itoa(frac)
	if frac < 10 {
		f = "0" + f
	}
	return strconv.Itoa(whole) + "." + f + "%"
}

func Ratio2(num, den int) string {
	if den <= 0 {
		return "0.00"
	}
	v := num * 100 / den
	frac := v % 100
	f := strconv.Itoa(frac)
	if frac < 10 {
		f = "0" + f
	}
	return strconv.Itoa(v/100) + "." + f
}

func Bar(bp, width int) string {
	filled := bp * width / ShareScale
	if bp > 0 && filled == 0 {
		filled = 1
	}
	if filled > width {
		filled = width
	}
	out := ""
	for i := 0; i < width; i++ {
		if i < filled {
			out += "#"
		} else {
			out += "."
		}
	}
	return out
}

func ActionName(a int) string {
	if a == Cooperate {
		return "Cooperate"
	}
	return "Defect"
}
