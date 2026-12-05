// Package pixel mengubah sprite pixel art menjadi SVG dan data URI, supaya
// realm bisa menampilkan gambar di gnoweb tanpa host gambar eksternal.
//
// Sprite = slice string; satu karakter = satu pixel. Karakter yang tidak ada
// di Palette dianggap transparan. Contoh:
//
//	hero := pixel.Sprite{".rr.", "rkkr", ".rr."}
//	pal := pixel.Palette{'r': "#b13e53", 'k': "#1a1c2c"}
//	md := pixel.Image("hero", hero, pal, 8) // "![hero](data:image/svg+xml;base64,...)"
package pixel

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Sprite: baris-baris pixel, semua baris harus sama panjang.
type Sprite []string

// Palette: karakter → warna CSS (mis. "#1a1c2c").
type Palette map[byte]string

const dataURIPrefix = "data:image/svg+xml;base64,"

// Size mengembalikan lebar dan tinggi sprite; panic kalau sprite kosong atau
// barisnya tidak sama panjang.
func (s Sprite) Size() (w, h int) {
	if len(s) == 0 || len(s[0]) == 0 {
		panic("empty sprite")
	}
	w = len(s[0])
	for _, row := range s {
		if len(row) != w {
			panic("ragged sprite")
		}
	}
	return w, len(s)
}

// SVG menggambar sprite sebagai <svg>. Pixel bersebelahan dengan warna sama
// dalam satu baris digabung jadi satu <rect> (run-length), supaya SVG kecil dan
// murah di-render. scale = ukuran tampilan 1 pixel (dalam px).
func SVG(s Sprite, p Palette, scale int) string {
	if scale < 1 {
		panic("scale must be >= 1")
	}
	w, h := s.Size()
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	sb.WriteString(strconv.Itoa(w * scale))
	sb.WriteString(`" height="`)
	sb.WriteString(strconv.Itoa(h * scale))
	sb.WriteString(`" viewBox="0 0 `)
	sb.WriteString(strconv.Itoa(w) + " " + strconv.Itoa(h))
	sb.WriteString(`" shape-rendering="crispEdges">`)
	for y, row := range s {
		for x := 0; x < w; {
			c := row[x]
			run := 1
			for x+run < w && row[x+run] == c {
				run++
			}
			if color, ok := p[c]; ok {
				sb.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) +
					`" width="` + strconv.Itoa(run) + `" height="1" fill="` + color + `"/>`)
			}
			x += run
		}
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

// DataURI membungkus SVG menjadi data URI base64 (diizinkan CSP gnoweb).
func DataURI(svg string) string {
	return dataURIPrefix + base64.StdEncoding.EncodeToString([]byte(svg))
}

// Image mengembalikan Markdown gambar siap pakai di Render().
// alt harus teks aman (bukan input pengguna mentah).
func Image(alt string, s Sprite, p Palette, scale int) string {
	return "![" + alt + "](" + DataURI(SVG(s, p, scale)) + ")"
}
