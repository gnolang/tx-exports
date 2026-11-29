package glossy

import (
	"encoding/base64"
	"strconv"
	"strings"
)

type Look struct {
	Tone, Eyes, Hat, Outfit int
}

const (
	Variants = 11
	Tones    = 12
	minSize  = 16
	maxSize  = 1024
	defSize  = 240
)

func ToneName(t int) string {
	return toneNames[clamp(t, Tones-1)]
}

func clamp(v, hi int) int {
	if v < 0 {
		return 0
	}
	if v > hi {
		return hi
	}
	return v
}

func (l Look) Clamped() Look {
	return Look{clamp(l.Tone, Tones-1), clamp(l.Eyes, Variants-1), clamp(l.Hat, Variants-1), clamp(l.Outfit, Variants-1)}
}

func normMood(m string) string {
	switch m {
	case "happy", "flat", "sad", "asleep", "ghost":
		return m
	}
	return "happy"
}

func hexVal(c byte) int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10
	case c >= 'A' && c <= 'F':
		return int(c-'A') + 10
	}
	return -1
}

func rgb(h string) (int, int, int, bool) {
	if len(h) != 7 || h[0] != '#' {
		return 0, 0, 0, false
	}
	var v [6]int
	for i := 0; i < 6; i++ {
		v[i] = hexVal(h[i+1])
		if v[i] < 0 {
			return 0, 0, 0, false
		}
	}
	return v[0]*16 + v[1], v[2]*16 + v[3], v[4]*16 + v[5], true
}

func distSq(a, b string) int {
	r1, g1, b1, _ := rgb(a)
	r2, g2, b2, _ := rgb(b)
	return (r1-r2)*(r1-r2) + (g1-g2)*(g1-g2) + (b1-b2)*(b1-b2)
}

func toBody(tone int, c string) int {
	a, b := distSq(c, palette[tone][1]), distSq(c, palette[tone][2])
	if b < a {
		return b
	}
	return a
}

func isHex(c string) bool {
	_, _, _, ok := rgb(c)
	return ok
}

func contrast(tone int, c string) string {
	if !isHex(c) || toBody(tone, c) >= shadeSq {
		return c
	}
	return toneContrast[tone]
}

func clashes(list []part, tone int) bool {
	for _, z := range list {
		c := z.s
		if isHex(z.f) {
			c = z.f
		}
		if isHex(c) {
			return toBody(tone, c) < clashSq
		}
	}
	return false
}

func onTone(list []part, tone int) []part {
	if tone < 0 || !clashes(list, tone) {
		return list
	}
	out := make([]part, len(list))
	for i, z := range list {
		out[i] = part{z.d, contrast(tone, z.f), contrast(tone, z.s), z.w}
	}
	return out
}

func writeParts(b *strings.Builder, list []part) {
	for _, z := range list {
		b.WriteString(`<path d="`)
		b.WriteString(z.d)
		b.WriteString(`" fill="`)
		b.WriteString(z.f)
		if z.s != "none" {
			b.WriteString(`" stroke="`)
			b.WriteString(z.s)
			b.WriteString(`" stroke-width="`)
			b.WriteString(z.w)
		}
		b.WriteString(`"/>`)
	}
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
	return "g" + strconv.FormatUint(uint64(h), 36)
}

func SVG(l Look, mood string, size int) string {
	l = l.Clamped()
	mood = normMood(mood)
	if size <= 0 {
		size = defSize
	}
	size = clamp(size, maxSize)
	if size < minSize {
		size = minSize
	}
	id := uid(l, mood)
	c := palette[l.Tone]
	tone := l.Tone
	if mood == "ghost" {
		c = ghost
		tone = -1
	}
	awake := mood == "happy" || mood == "flat" || mood == "sad"

	var b strings.Builder
	b.Grow(6144)
	w := func(parts ...string) {
		for _, p := range parts {
			b.WriteString(p)
		}
	}
	w(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="-20 -30 240 250" width="`, strconv.Itoa(size), `" height="`, strconv.Itoa(size*250/240), `">`)
	w(`<defs><clipPath id="`, id, `c"><path d="`, body, `"/></clipPath>`)
	w(`<radialGradient id="`, id, `b" cx="38%" cy="30%" r="75%"><stop offset="0" stop-color="`, c[0], `"/><stop offset=".55" stop-color="`, c[1], `"/><stop offset="1" stop-color="`, c[2], `"/></radialGradient>`)
	w(`<radialGradient id="`, id, `f" cx="40%" cy="30%" r="80%"><stop offset="0" stop-color="`, c[1], `"/><stop offset="1" stop-color="`, c[2], `"/></radialGradient>`)
	w(`<radialGradient id="`, id, `s"><stop offset="0" stop-color="#3A2A1A" stop-opacity=".28"/><stop offset="1" stop-color="#3A2A1A" stop-opacity="0"/></radialGradient>`)
	if l.Hat == 0 {
		w(`<radialGradient id="`, id, `a" cx="35%" cy="30%" r="70%"><stop offset="0" stop-color="#FFE3EE"/><stop offset="1" stop-color="`, c[1], `"/></radialGradient>`)
	}
	w(`</defs><ellipse cx="100" cy="198" rx="62" ry="10" fill="url(#`, id, `s)"/>`)
	if mood == "ghost" {
		w(`<g opacity=".7">`)
	} else {
		w(`<g>`)
	}
	if l.Hat == 0 {
		w(`<path d="M100 40C98 26 104 16 114 14" fill="none" stroke="#3A2436" stroke-width="3.5" stroke-linecap="round"/><circle cx="116" cy="13" r="7" fill="url(#`, id, `a)" stroke="#3A2436" stroke-width="2.5"/><circle cx="114" cy="11" r="2" fill="#FFF" opacity=".9"/>`)
	}
	limb := `f)"/>`
	w(`<ellipse cx="30" cy="132" rx="15" ry="11" transform="rotate(-30 30 132)" fill="url(#`, id, limb)
	w(`<ellipse cx="172" cy="130" rx="15" ry="11" transform="rotate(30 172 130)" fill="url(#`, id, limb)
	w(`<ellipse cx="72" cy="186" rx="20" ry="12" fill="url(#`, id, limb)
	w(`<ellipse cx="128" cy="186" rx="20" ry="12" fill="url(#`, id, limb)
	w(`<path d="`, body, `" fill="url(#`, id, `b)"/>`)
	w(`<ellipse cx="68" cy="70" rx="24" ry="13" fill="#FFF" opacity=".55" transform="rotate(-28 68 70)"/><ellipse cx="56" cy="92" rx="5" ry="4" fill="#FFF" opacity=".5"/><path d="M150 70l3-8 3 8 8 3-8 3-3 8-3-8-8-3z" fill="#FFF" opacity=".75"/><path d="M40 150C60 176 140 176 160 150" fill="none" stroke="#FFF" stroke-opacity=".18" stroke-width="6" stroke-linecap="round"/></g>`)
	w(`<g stroke-linecap="round" stroke-linejoin="round">`)
	if l.Outfit > 0 {
		w(`<g clip-path="url(#`, id, `c)">`)
		writeParts(&b, onTone(outfitParts[l.Outfit], tone))
		w(`</g>`)
	}
	if awake && l.Eyes == 0 {
		w(`<ellipse cx="76" cy="112" rx="13" ry="14" fill="`, ink, `"/><ellipse cx="124" cy="112" rx="13" ry="14" fill="`, ink, `"/><circle cx="80" cy="106" r="5" fill="#FFF"/><circle cx="128" cy="106" r="5" fill="#FFF"/><circle cx="72" cy="117" r="2" fill="#FFF" opacity=".7"/><circle cx="120" cy="117" r="2" fill="#FFF" opacity=".7"/>`)
	}
	if mood == "asleep" {
		w(`<path d="M64 112Q76 121 88 112M112 112Q124 121 136 112" fill="none" stroke="`, ink, `" stroke-width="4"/>`)
	}
	if mood == "ghost" {
		w(`<g fill="none" stroke="#8E7FA8" stroke-width="3" stroke-dasharray="4 4" stroke-linecap="butt"><ellipse cx="76" cy="112" rx="11" ry="12"/><ellipse cx="124" cy="112" rx="11" ry="12"/></g>`)
	}
	if mood == "happy" || mood == "asleep" {
		w(`<g fill="#FF5C93" opacity=".45"><ellipse cx="58" cy="134" rx="12" ry="7"/><ellipse cx="142" cy="134" rx="12" ry="7"/></g>`)
	}
	mouth := ""
	switch mood {
	case "happy":
		mouth = "M88 136Q100 148 112 136"
	case "flat", "asleep":
		mouth = "M90 140H110"
	case "sad":
		mouth = "M88 144Q100 134 112 144"
	}
	if mouth != "" {
		w(`<path d="`, mouth, `" fill="none" stroke="`, ink, `" stroke-width="4"/>`)
	}
	if awake {
		writeParts(&b, eyeParts[l.Eyes])
	}
	writeParts(&b, onTone(hatParts[l.Hat], tone))
	w(`</g></svg>`)
	return b.String()
}

func DataURI(l Look, mood string, size int) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(SVG(l, mood, size)))
}
