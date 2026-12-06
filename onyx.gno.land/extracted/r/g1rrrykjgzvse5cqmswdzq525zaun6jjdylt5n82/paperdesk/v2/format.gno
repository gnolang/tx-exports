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
	return sign + "$" + group(whole) + "." + pad(itoa(cents), 2)
}

// group writes n with thousands separators: 1234567 -> "1,234,567".
func group(n int64) string {
	ws := itoa(n)
	out := ""
	for i, c := range ws {
		if i > 0 && (len(ws)-i)%3 == 0 {
			out += ","
		}
		out += string(c)
	}
	return out
}

// fmtPrice formats a micro-USD price with at least 2 and at most 6 decimals.
func fmtPrice(m int64) string {
	whole := m / Micro
	frac := pad(itoa(m%Micro), 6)
	for len(frac) > 2 && frac[len(frac)-1] == '0' {
		frac = frac[:len(frac)-1]
	}
	return "$" + group(whole) + "." + frac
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
	if hund == 0 {
		sign = "" // never print "-0.00%"
	}
	return sign + itoa(hund/100) + "." + pad(itoa(hund%100), 2) + "%"
}

func sideName(s int) string {
	if s == Long {
		return "long"
	}
	return "short"
}

// fmtAge formats an age in seconds as "42s", "7m", "5h 12m" or "3d 4h".
func fmtAge(secs int64) string {
	switch {
	case secs < 0:
		return "0s"
	case secs < 60:
		return itoa(secs) + "s"
	case secs < 3600:
		return itoa(secs/60) + "m"
	case secs < 86400:
		return itoa(secs/3600) + "h " + itoa(secs%3600/60) + "m"
	}
	return itoa(secs/86400) + "d " + itoa(secs%86400/3600) + "h"
}

// fmtSignedPct is fmtPct with an explicit "+" for gains.
func fmtSignedPct(ppm int64) string {
	if ppm > 0 {
		return "+" + fmtPct(ppm)
	}
	return fmtPct(ppm)
}

// spark draws up to n of the newest prices as a one-line block chart,
// scaled between their own minimum and maximum.
func spark(pts []Point, n int) string {
	if len(pts) > n {
		pts = pts[len(pts)-n:]
	}
	if len(pts) == 0 {
		return ""
	}
	bars := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	lo, hi := pts[0].Price, pts[0].Price
	for _, p := range pts {
		if p.Price < lo {
			lo = p.Price
		}
		if p.Price > hi {
			hi = p.Price
		}
	}
	out := ""
	for _, p := range pts {
		lvl := 3
		if hi > lo {
			lvl = int((p.Price - lo) * 7 / (hi - lo))
		}
		out += bars[lvl]
	}
	return out
}
