package card

import "strconv"

// svg builds a URL-encoded SVG, ready for a data: URL: gnoweb and browsers read it as it is, with no
// base64 to compute. Values must have no spaces, '#' or '<': path and transform lists use commas,
// and colours are "%23RRGGBB" (see hex). It's a string, since adding to one costs a fraction of the
// gas a strings.Builder does.
type svg struct{ out string }

// head starts the data: URL. gnoweb's markdown drops an SVG image without a parameter (the ';').
const head = "data:image/svg+xml;charset=utf-8,"

// el writes an element with its attributes, name then value; open leaves it open.
func (s *svg) el(name string, attrs ...string) { s.out += tag(name, attrs) + "/%3E" }

func (s *svg) open(name string, attrs ...string) { s.out += tag(name, attrs) + "%3E" }

func (s *svg) close(name string) { s.out += "%3C/" + name + "%3E" }

func tag(name string, attrs []string) string {
	out := "%3C" + name
	for i := 0; i+1 < len(attrs); i += 2 {
		out += "%20" + attrs[i] + "='" + attrs[i+1] + "'"
	}
	return out
}

// text sets pieces in a row in a style, with the baseline at (x, y). Each piece is a phrase in words,
// or is set character by character. anchor is where x is: 'l' at the start, 'm' the middle, 'r' the
// end. It returns the width.
func (s *svg) text(style string, x, y int, anchor byte, fill string, pieces ...string) int {
	var keys []string
	total := 0
	for _, p := range pieces {
		if w, ok := widths[style+p]; ok {
			keys = append(keys, style+p)
			total += w
			continue
		}
		for _, r := range p {
			k := style + string(r)
			keys = append(keys, k)
			total += widths[k]
		}
	}
	at := x * unit
	switch anchor {
	case 'm':
		at -= total / 2
	case 'r':
		at -= total
	}
	run, dx := "", 0
	for _, k := range keys {
		if d := words[k]; d != "" {
			run += "%3Cpath%20transform='translate(" + strconv.Itoa(dx) + ")'%20d='" + d + "'/%3E"
		}
		dx += widths[k]
	}
	s.open("g", "fill", fill, "transform", "translate("+quarters(at)+","+strconv.Itoa(y)+")scale(.25)")
	s.out += run
	s.close("g")
	return (total + unit - 1) / unit
}

const unit = 4 // of words, per card pixel

// quarters writes n/4 as a decimal.
func quarters(n int) string {
	if n < 0 {
		return "-" + quarters(-n)
	}
	return strconv.Itoa(n/4) + [...]string{"", ".25", ".5", ".75"}[n%4]
}

// stops writes a gradient's stops, one hard-edged band per colour, n bands in all.
func (s *svg) stops(cs []string, n int) {
	for i := 0; i < n; i++ {
		c := hex(cs[i%len(cs)])
		s.el("stop", "offset", strconv.Itoa(i*100/n)+"%25", "stop-color", c)
		s.el("stop", "offset", strconv.Itoa((i+1)*100/n)+"%25", "stop-color", c)
	}
}

// fade writes a gradient's two stops.
func (s *svg) fade(from, to string) {
	s.el("stop", "stop-color", from)
	s.el("stop", "offset", "1", "stop-color", to)
}

// hex is a colour as an attribute value.
func hex(rgb string) string { return "%23" + rgb }

// mix is a + (b-a)*pct/100, for two RRGGBB colours.
func mix(a, b string, pct int) string {
	out := ""
	for i := 0; i < 6; i += 2 {
		x, _ := strconv.ParseInt(a[i:i+2], 16, 64)
		y, _ := strconv.ParseInt(b[i:i+2], 16, 64)
		v := strconv.FormatInt((x*100+(y-x)*int64(pct)+50)/100, 16)
		if len(v) < 2 {
			v = "0" + v
		}
		out += v
	}
	return out
}
