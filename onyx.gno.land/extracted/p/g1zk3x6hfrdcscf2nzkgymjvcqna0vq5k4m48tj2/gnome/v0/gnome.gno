package gnome

import (
	"encoding/base64"
	"strconv"
	"strings"
)

type Look struct {
	Tone   int
	Eyes   int
	Hat    int
	Outfit int
}

const (
	Tones    = 12
	Variants = 11
	minSize  = 32
	defSize  = 160
	maxSize  = 512
)

var coats = [11]string{"#3f6fd8", "#2f9e6a", "#d4473f", "#7a52cc", "#e08a2e", "#2a8fa3", "#c2477f", "#556070", "#8a6a3a", "#3b3f8f", "#e3b23c"}

var flowers = [5]string{"#ff85b5", "#ffd84d", "#7fe0ae", "#7fb8ff", "#fff"}

func clamp(v, n int) int {
	if v < 0 {
		return 0
	}
	if v >= n {
		return n - 1
	}
	return v
}

func (l Look) Clamped() Look {
	return Look{clamp(l.Tone, Tones), clamp(l.Eyes, Variants), clamp(l.Hat, Variants), clamp(l.Outfit, Variants)}
}

func normMood(m string) string {
	switch m {
	case "happy", "flat", "sad", "asleep", "ghost":
		return m
	}
	return "happy"
}

func uid(l Look, mood string) string {
	h := uint32(2166136261)
	mix := func(v int) {
		h ^= uint32(v)
		h *= 16777619
	}
	mix(l.Tone)
	mix(l.Eyes)
	mix(l.Hat)
	mix(l.Outfit)
	for i := 0; i < len(mood); i++ {
		mix(int(mood[i]))
	}
	return "n" + strconv.FormatUint(uint64(h), 36)
}

func writeParts(b *strings.Builder, list []part) {
	for _, z := range list {
		b.WriteString(`<path d="`)
		b.WriteString(z.d)
		b.WriteString(`" fill="`)
		b.WriteString(z.f)
		b.WriteString(`"`)
		if z.s != "none" && z.w != "0" {
			b.WriteString(` stroke="`)
			b.WriteString(z.s)
			b.WriteString(`" stroke-width="`)
			b.WriteString(z.w)
			b.WriteString(`"`)
		}
		b.WriteString(`/>`)
	}
}

func itoa(v int) string { return strconv.Itoa(v) }

func SVG(l Look, mood string, size int) string {
	l = l.Clamped()
	mood = normMood(mood)
	if size <= 0 {
		size = defSize
	}
	size = clamp(size, maxSize+1)
	if size < minSize {
		size = minSize
	}
	id := uid(l, mood)
	ghostly := mood == "ghost"
	pal := palette[l.Tone]
	coat := coats[l.Outfit]
	skin := "#ffc9a3"
	if ghostly {
		pal = ghost
		coat = "#e6def2"
		skin = "#efe8f7"
	}
	awake := mood == "happy" || mood == "flat" || mood == "sad"
	droop := 12
	if mood == "sad" || mood == "asleep" {
		droop = 26
	}
	tipX := 118 + droop
	tipY := 12 + droop*3/10

	var b strings.Builder
	b.Grow(5120)
	w := func(parts ...string) {
		for _, p := range parts {
			b.WriteString(p)
		}
	}
	w(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 -10 200 230" width="`, itoa(size), `" height="`, itoa(size*230/200), `">`)
	w(`<defs><linearGradient id="`, id, `h" x1="0" x2="1"><stop offset="0" stop-color="`, pal[0], `"/><stop offset=".55" stop-color="`, pal[1], `"/><stop offset="1" stop-color="`, pal[2], `"/></linearGradient></defs>`)
	if ghostly {
		w(`<g opacity=".7">`)
	} else {
		w(`<g>`)
	}
	w(`<ellipse cx="100" cy="212" rx="58" ry="7" fill="#000" opacity=".18"/>`)
	w(`<ellipse cx="74" cy="204" rx="20" ry="11" fill="#5a3a2e"/><ellipse cx="126" cy="204" rx="20" ry="11" fill="#5a3a2e"/>`)
	w(`<path d="M44 200C38 160 52 130 100 126C148 130 162 160 156 200Z" fill="`, coat, `"/>`)
	w(`<rect x="44" y="172" width="112" height="10" rx="4" fill="#3b2a24"/><rect x="90" y="170" width="20" height="14" rx="3" fill="#f2c14e"/>`)
	w(`<circle cx="100" cy="104" r="44" fill="`, skin, `"/>`)
	if awake {
		if l.Eyes > 0 {
			w(`<g transform="translate(100 96) scale(.62) translate(-100 -112)" stroke-linecap="round" stroke-linejoin="round">`)
			writeParts(&b, eyeParts[l.Eyes])
			w(`</g>`)
		} else {
			w(`<ellipse cx="85" cy="96" rx="6" ry="7" fill="`, ink, `"/><ellipse cx="115" cy="96" rx="6" ry="7" fill="`, ink, `"/><circle cx="87" cy="93" r="2" fill="#fff"/><circle cx="117" cy="93" r="2" fill="#fff"/>`)
		}
	} else if ghostly {
		w(`<g fill="none" stroke="#8E7FA8" stroke-width="2.5" stroke-dasharray="3 3"><circle cx="85" cy="96" r="6"/><circle cx="115" cy="96" r="6"/></g>`)
	} else {
		w(`<g fill="none" stroke="`, ink, `" stroke-width="3" stroke-linecap="round"><path d="M78 96Q85 101 92 96"/><path d="M108 96Q115 101 122 96"/></g>`)
	}
	w(`<path d="M58 112C56 150 78 176 100 182C122 176 144 150 142 112C128 124 72 124 58 112Z" fill="#fbf6ee"/>`)
	w(`<circle cx="60" cy="118" r="11" fill="#fbf6ee"/><circle cx="140" cy="118" r="11" fill="#fbf6ee"/>`)
	w(`<path d="M78 120Q90 112 100 118Q110 112 122 120Q110 128 100 122Q90 128 78 120Z" fill="#f1e9dd"/>`)
	w(`<circle cx="100" cy="112" r="12" fill="#ff9f8a"/>`)
	if mood == "happy" {
		w(`<g fill="#ff5c78" opacity=".35"><ellipse cx="74" cy="110" rx="7" ry="4"/><ellipse cx="126" cy="110" rx="7" ry="4"/></g>`)
	}
	if l.Hat == 9 {
		w(`<path d="M40 86C40 34 160 34 160 86Z" fill="#e2483f"/><circle cx="76" cy="62" r="7" fill="#fff"/><circle cx="112" cy="52" r="6" fill="#fff"/><circle cx="136" cy="72" r="6" fill="#fff"/><rect x="44" y="80" width="112" height="9" rx="4.5" fill="#fff4e6"/>`)
	} else {
		w(`<path d="M54 84C64 56 84 22 `, itoa(tipX), ` `, itoa(tipY), `C132 40 148 62 146 84Z" fill="url(#`, id, `h)"/>`)
		w(`<rect x="50" y="78" width="100" height="12" rx="6" fill="`, pal[2], `"/>`)
		switch l.Hat {
		case 2:
			w(`<circle cx="`, itoa(tipX), `" cy="`, itoa(tipY), `" r="10" fill="#fff"/>`)
		case 3:
			w(`<path d="M54 80l8-14 8 14 8-14 8 14 8-14 8 14 8-14 8 14 8-14 8 14 8-14 6 14Z" fill="#f2c14e"/>`)
		case 4:
			w(`<path d="M`, itoa(tipX), ` `, itoa(tipY-12), `l4 9 10 1-8 6 3 10-9-6-9 6 3-10-8-6 10-1z" fill="#f2c14e"/>`)
		case 5:
			for i, x := range []int{62, 82, 100, 118, 138} {
				w(`<circle cx="`, itoa(x), `" cy="80" r="6" fill="`, flowers[i], `"/>`)
			}
		case 7:
			w(`<circle cx="`, itoa(tipX), `" cy="`, itoa(tipY+4), `" r="7" fill="#f2c14e"/>`)
		case 10:
			w(`<ellipse cx="100" cy="6" rx="26" ry="6" fill="none" stroke="#f2c14e" stroke-width="4"/>`)
		}
	}
	w(`</g></svg>`)
	return b.String()
}

func DataURI(l Look, mood string, size int) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(SVG(l, mood, size)))
}
