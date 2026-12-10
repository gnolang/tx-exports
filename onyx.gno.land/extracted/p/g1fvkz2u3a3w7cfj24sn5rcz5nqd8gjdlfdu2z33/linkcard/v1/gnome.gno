package linkcard

import (
	"crypto/sha256"
	"strings"
)

// Every seed maps to one gnome, always the same one. The hash picks the
// hat, beard, skin, eyes, background and one accessory, which gives
// 8*6*5*4*6*4 = 23,040 distinct gnomes.
var (
	hatColors   = []string{"#d62828", "#1d4ed8", "#2f9e44", "#7b2cbf", "#f77f00", "#0f766e", "#be185d", "#334155"}
	beardColors = []string{"#f8f9fa", "#dee2e6", "#e9c46a", "#b08968", "#6c584c", "#f4a261"}
	skinTones   = []string{"#ffd7ba", "#f1c27d", "#e0ac69", "#c68642", "#8d5524"}
	bgColors    = []string{"#fde68a", "#bfdbfe", "#bbf7d0", "#fecdd3", "#ddd6fe", "#fed7aa"}
)

// GnomeTraits describes the features picked for a seed.
type GnomeTraits struct {
	Hat, Beard, Skin, Background string
	Eyes                         int // 0 dots, 1 happy, 2 sleepy, 3 wink
	Accessory                    int // 0 none, 1 star, 2 glasses, 3 patch
	Tilt                         int // hat tip offset, -12..12
}

// Traits derives the gnome for seed. The same seed always gives the
// same gnome; an empty seed is allowed.
func Traits(seed string) GnomeTraits {
	h := sha256.Sum256([]byte("signpost/gnome/v1:" + seed))
	return GnomeTraits{
		Hat:        hatColors[int(h[0])%len(hatColors)],
		Beard:      beardColors[int(h[1])%len(beardColors)],
		Skin:       skinTones[int(h[2])%len(skinTones)],
		Background: bgColors[int(h[3])%len(bgColors)],
		Eyes:       int(h[4]) % 4,
		Accessory:  int(h[5]) % 4,
		Tilt:       int(h[6])%25 - 12,
	}
}

// GnomeSVG returns the gnome for seed as a standalone SVG document of
// the given pixel size.
func GnomeSVG(seed string, size int) string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(int64(size)) +
		`" height="` + itoa(int64(size)) + `" viewBox="0 0 120 120">` +
		gnomeShapes(Traits(seed)) + `</svg>`
}

// Gnome returns the gnome for seed as a markdown image for gnoweb.
func Gnome(seed string, size int, alt string) string {
	return Image(alt, GnomeSVG(seed, size))
}

// gnomeShapes draws a gnome in a 120x120 box.
func gnomeShapes(t GnomeTraits) string {
	var b strings.Builder
	b.WriteString(`<circle cx="60" cy="60" r="60" fill="` + t.Background + `"/>`)
	// Hat: a tall cone with a soft brim.
	tip := itoa(int64(60 + t.Tilt))
	b.WriteString(`<path d="M28 60 Q60 52 92 60 L` + tip + ` 6 Z" fill="` + t.Hat + `"/>`)
	b.WriteString(`<ellipse cx="60" cy="60" rx="34" ry="7" fill="` + t.Hat + `" opacity="0.85"/>`)
	if t.Accessory == 1 {
		b.WriteString(`<path d="M60 30 l3 6 6 1-5 4 1 6-5-3-5 3 1-6-5-4 6-1z" fill="#ffe066"/>`)
	}
	// Face.
	b.WriteString(`<circle cx="60" cy="72" r="20" fill="` + t.Skin + `"/>`)
	// Beard, drawn over the lower face.
	b.WriteString(`<path d="M38 74 Q40 112 60 116 Q80 112 82 74 Q72 88 60 86 Q48 88 38 74 Z" fill="` + t.Beard + `"/>`)
	// Eyes.
	switch t.Eyes {
	case 0:
		b.WriteString(`<circle cx="52" cy="68" r="2.6" fill="#1f2937"/><circle cx="68" cy="68" r="2.6" fill="#1f2937"/>`)
	case 1:
		b.WriteString(`<path d="M48 69 q4-5 8 0 M64 69 q4-5 8 0" stroke="#1f2937" stroke-width="2.2" fill="none" stroke-linecap="round"/>`)
	case 2:
		b.WriteString(`<path d="M48 68 h8 M64 68 h8" stroke="#1f2937" stroke-width="2.2" stroke-linecap="round"/>`)
	default:
		b.WriteString(`<circle cx="52" cy="68" r="2.6" fill="#1f2937"/><path d="M64 69 q4-5 8 0" stroke="#1f2937" stroke-width="2.2" fill="none" stroke-linecap="round"/>`)
	}
	if t.Accessory == 2 {
		b.WriteString(`<g stroke="#1f2937" stroke-width="1.8" fill="none"><circle cx="52" cy="68" r="6"/><circle cx="68" cy="68" r="6"/><path d="M58 68 h4"/></g>`)
	}
	if t.Accessory == 3 {
		b.WriteString(`<path d="M44 60 L76 76" stroke="#1f2937" stroke-width="1.5"/><ellipse cx="68" cy="68" rx="5.5" ry="4.5" fill="#1f2937"/>`)
	}
	// Nose and a little mustache.
	b.WriteString(`<circle cx="60" cy="77" r="6" fill="#f28482"/>`)
	b.WriteString(`<path d="M50 84 Q55 80 60 84 Q65 80 70 84 Q65 88 60 86 Q55 88 50 84 Z" fill="` + t.Beard + `" opacity="0.9"/>`)
	return b.String()
}
