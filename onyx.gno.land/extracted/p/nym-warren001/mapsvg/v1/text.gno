package mapsvg

// Text costs gas per character, and the GnoVM charges far more for an
// interpreted loop step than for a builtin conversion or concatenation. So
// the code below scans each string once, does as little as possible for an
// ordinary letter, and leaves copying, counting and cutting to slicing and
// []rune conversions.

// maxLine is the most columns a tile shows on one line of its title (see
// cols: a wide character takes two).
const maxLine = 12

// clean returns s without the characters that would break or spoof the
// SVG — control characters (XML forbids them; one would make the whole
// image fail to load), invalid UTF-8, noncharacters, bidi controls — with
// whitespace runs collapsed to one space, the ends trimmed, and at most max
// runes kept. special reports whether the result holds a character that
// esc must escape.
func clean(s string, max int) (out string, special bool) {
	if len(s) > 4*max {
		// A rune is at most 4 bytes. A rune cut in half here decodes as
		// invalid UTF-8 below and is dropped.
		s = s[:4*max]
	}
	start := 0 // out + s[start:i] is the result so far
	for i, r := range s {
		if r >= 'A' && r <= '~' {
			continue // letters and harmless punctuation: copied as they stand
		}
		if r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == 0x2028 || r == 0x2029 {
			// Keep one plain space between words, none at the start.
			var last byte
			if start < i {
				last = s[i-1]
			} else if out != "" {
				last = out[len(out)-1]
			}
			if r == ' ' && last != 0 && last != ' ' {
				continue
			}
			out += s[start:i]
			if last != 0 && last != ' ' {
				out += " "
			}
			start = i + runeLen(s, i, r)
			continue
		}
		if r >= '!' && r < 0x7f || r >= 0xa0 && !banned(r) {
			if r == '"' || r == '&' || r == '\'' || r == '<' || r == '>' {
				special = true
			}
			continue
		}
		out += s[start:i] // drop r
		start = i + runeLen(s, i, r)
	}
	out += s[start:]
	if len(out) > max {
		if rs := []rune(out); len(rs) > max {
			out = string(rs[:max])
		}
	}
	if out != "" && out[len(out)-1] == ' ' {
		out = out[:len(out)-1]
	}
	return out, special
}

// banned reports whether a non-ASCII rune must not reach the SVG.
func banned(r rune) bool {
	return r == 0xfffd || r == 0xfeff ||
		r&0xfffe == 0xfffe || r >= 0xfdd0 && r <= 0xfdef || // noncharacters
		r == 0x061c || r >= 0x200e && r <= 0x200f || r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069
}

// runeLen returns the number of bytes the range loop consumed for r at s[i]:
// an invalid byte decodes as U+FFFD but is one byte long.
func runeLen(s string, i int, r rune) int {
	switch {
	case r < 0x80:
		return 1
	case r < 0x800:
		return 2
	case r == 0xfffd:
		if i+2 < len(s) && s[i] == 0xef && s[i+1] == 0xbf && s[i+2] == 0xbd {
			return 3
		}
		return 1
	case r < 0x10000:
		return 3
	}
	return 4
}

// esc escapes the five XML specials in s.
func esc(s string) string {
	out, start := "", 0
	for i, r := range s {
		if r > '>' {
			continue
		}
		var e string
		switch r {
		case '&':
			e = "&amp;"
		case '<':
			e = "&lt;"
		case '>':
			e = "&gt;"
		case '"':
			e = "&quot;"
		case '\'':
			e = "&#39;"
		default:
			continue
		}
		out += s[start:i] + e
		start = i + 1
	}
	return out + s[start:]
}

// text returns s cleaned, cut to max columns (marked with "…") and
// escaped: ready to place between SVG tags.
func text(s string, max int) string {
	c, special := clean(s, 4*max)
	c = cut(c, max)
	if special {
		return esc(c)
	}
	return c
}

// Layout counts monospace columns, not characters: CJK, Hangul, fullwidth
// forms and emoji are drawn about an em across, nearly twice the 0.6 em of
// a Latin letter, so they take two. Every column takes at least one byte
// of UTF-8, which gives cheap early exits; a string with as many runes as
// bytes is plain ASCII, a column per byte.

// wide reports whether r takes two columns. Erring wide only shrinks or
// shortens a title, so whole blocks are counted.
func wide(r rune) bool {
	return r >= 0x1100 && r <= 0x115f || // Hangul jamo
		r >= 0x2600 && r <= 0x27bf || // symbols and dingbats, many emoji
		r >= 0x2e80 && r <= 0xa4cf || // CJK, kana, bopomofo, Yi
		r >= 0xac00 && r <= 0xd7a3 || // Hangul syllables
		r >= 0xf900 && r <= 0xfaff || // CJK compatibility ideographs
		r >= 0xfe30 && r <= 0xfe4f || // CJK compatibility forms
		r >= 0xff00 && r <= 0xff60 || r >= 0xffe0 && r <= 0xffe6 || // fullwidth forms
		r >= 0x1f000 && r <= 0x1faff || // emoji and pictographs
		r >= 0x20000 && r <= 0x3fffd // CJK extensions
}

// cols returns the number of columns s takes.
func cols(s string) int {
	rs := []rune(s)
	if len(rs) == len(s) {
		return len(s)
	}
	n := len(rs)
	for _, r := range rs {
		if r >= 0x1100 && wide(r) {
			n++
		}
	}
	return n
}

// cut shortens s to at most max columns, marking a cut with "…" (and not
// leaving a space before it).
func cut(s string, max int) string {
	if len(s) <= max {
		return s // no more bytes than columns allowed
	}
	rs := []rune(s)
	keep := max - 1 // characters kept before the "…"
	if len(rs) != len(s) {
		// Keep the characters that fit in max-1 columns, unless all of
		// s fits in max.
		w, k := 0, -1
		for i, r := range rs {
			w++
			if r >= 0x1100 && wide(r) {
				w++
			}
			if k < 0 && w >= max {
				k = i
			}
		}
		if w <= max {
			return s
		}
		keep = k
	}
	rs = rs[:keep]
	if len(rs) > 0 && rs[len(rs)-1] == ' ' {
		rs = rs[:len(rs)-1]
	}
	return string(rs) + "…"
}

// font is a title size and its baselines, in tile coordinates.
type font struct {
	size   string
	one    string // baseline of a single line
	top    string // baselines of two lines
	bottom string
}

// fontFor returns the largest monospace size at which lines of n columns
// fit the 44-unit text area of a tile (a monospace advance is 0.6 em), and
// its rank (0 is largest), so that layouts can be compared.
func fontFor(n int) (font, int) {
	switch {
	case n <= 8:
		return font{"9", "5.5", ".5", "10.5"}, 0
	case n == 9:
		return font{"8", "5", "1", "10"}, 1
	case n == 10:
		return font{"7", "5", "1", "9"}, 2
	case n == 11:
		return font{"6.5", "5", "1", "8.5"}, 3
	}
	return font{"6", "4.5", "1", "8"}, 4
}

// label lays a room title out on its tile: one line, or two split at the
// space that balances them best, whichever allows the larger type (or
// shows more of a long title). Each line holds at most maxLine columns;
// longer ones end in "…". The slug stands in for an empty title.
func label(title, slug string) (top, bottom string, f font) {
	c, special := clean(title, 3*maxLine)
	if c == "" {
		if c, special = clean(slug, 3*maxLine); c == "" {
			c = "?"
		}
	}
	top = c
	if len(c) <= 8 {
		// At most 8 bytes, so at most 8 columns: one line, largest type.
		f, _ = fontFor(0)
	} else {
		n := len([]rune(c))
		if n != len(c) {
			n = cols(c) // not plain ASCII
		}
		var rank int
		f, rank = fontFor(n)
		split, longest := -1, n
		for i, r := range c {
			if r != ' ' {
				continue
			}
			a := i
			if n != len(c) {
				a = cols(c[:i])
			}
			m := n - a - 1
			if a > m {
				m = a
			}
			if m < longest {
				split, longest = i, m
			}
		}
		if split >= 0 {
			// Two lines win if they allow larger type, or if the title
			// would be cut on one line anyway.
			if f2, rank2 := fontFor(longest); rank2 < rank || n > maxLine {
				top, bottom, f = c[:split], c[split+1:], f2
			}
		}
		top, bottom = cut(top, maxLine), cut(bottom, maxLine)
	}
	if special {
		top, bottom = esc(top), esc(bottom)
	}
	return top, bottom, f
}
