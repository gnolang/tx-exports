package paperdesk

import "strconv"

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func pad(s string, width int) string {
	for len(s) < width {
		s = "0" + s
	}
	return s
}

// fmtUSD formats micro-USD as $1,234.56 (truncated to cents).
func fmtUSD(m int64) string {
	sign := ""
	if m < 0 {
		sign = "-"
		m = -m
	}
	whole := m / Micro
	cents := (m % Micro) / 10_000
	ws := itoa(whole)
	out := ""
	for i, c := range ws {
		if i > 0 && (len(ws)-i)%3 == 0 {
			out += ","
		}
		out += string(c)
	}
	return sign + "$" + out + "." + pad(itoa(cents), 2)
}

// fmtPrice formats a micro-USD price with at least 2 and at most 6 decimals.
func fmtPrice(m int64) string {
	whole := m / Micro
	frac := pad(itoa(m%Micro), 6)
	for len(frac) > 2 && frac[len(frac)-1] == '0' {
		frac = frac[:len(frac)-1]
	}
	return "$" + itoa(whole) + "." + frac
}

// fmtPct formats a ratio given in parts-per-million as a percentage with
// two decimals, e.g. 12_345 -> "1.23%".
func fmtPct(ppm int64) string {
	sign := ""
	if ppm < 0 {
		sign = "-"
		ppm = -ppm
	}
	hund := ppm / 100 // hundredths of a percent
	return sign + itoa(hund/100) + "." + pad(itoa(hund%100), 2) + "%"
}

func sideName(s int) string {
	if s == Long {
		return "long"
	}
	return "short"
}
