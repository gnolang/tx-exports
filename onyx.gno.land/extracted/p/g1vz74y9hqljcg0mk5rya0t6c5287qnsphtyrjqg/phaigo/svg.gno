package phaigo

import (
	"encoding/base64"
	"strconv"
)

// ProgressBarSVG renders a horizontal bar filled to done/total, using integer
// math only. colorHex must be "#rrggbb"; anything else falls back to a default.
func ProgressBarSVG(done, total int64, width, height int, colorHex string) string {
	if width < 20 {
		width = 20
	}
	if height < 8 {
		height = 8
	}
	if !isHexColor(colorHex) {
		colorHex = "#d9480f"
	}
	pct := Percent(done, total)
	fill := width * int(pct) / 100
	w := strconv.Itoa(width)
	h := strconv.Itoa(height)
	r := strconv.Itoa(height / 2)
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + w + `" height="` + h +
		`" viewBox="0 0 ` + w + ` ` + h + `">` +
		`<rect width="` + w + `" height="` + h + `" rx="` + r + `" fill="#e9ecef"/>` +
		`<rect width="` + strconv.Itoa(fill) + `" height="` + h + `" rx="` + r + `" fill="` + colorHex + `"/>` +
		`</svg>`
}

// ProgressBarImage returns a markdown image with the SVG inlined as a
// base64 data URI, which is the form gnoweb accepts.
func ProgressBarImage(alt string, done, total int64, width, height int, colorHex string) string {
	svg := ProgressBarSVG(done, total, width, height, colorHex)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// Percent returns floor(100*done/total) clamped to [0,100] without overflowing.
func Percent(done, total int64) int64 {
	if total <= 0 || done <= 0 {
		return 0
	}
	if done >= total {
		return 100
	}
	if done <= maxInt64/100 {
		return done * 100 / total
	}
	return done / (total / 100)
}

func isHexColor(s string) bool {
	if len(s) != 7 || s[0] != '#' {
		return false
	}
	for i := 1; i < 7; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}
