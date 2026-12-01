// Package chartsvg renders deterministic, zero-dependency inline SVG charts
// and gnoweb-safe base64 data URIs for on-chain probability trajectories and
// YES/NO split bars, alongside plain-text Unicode fallbacks.
package chartsvg

import (
	"encoding/base64"
	"strconv"
	"strings"
)

const (
	ColorPaper   = "#FAF8F5"
	ColorBorder  = "#E4E0D8"
	ColorInk     = "#121417"
	ColorMuted   = "#666C77"
	ColorYes     = "#0E7A56"
	ColorNo      = "#C83E2B"
	ColorMidline = "#D2CCC0"
)

// Sparkline builds an SVG probability chart for a series of basis-point values
// (0..10000). Safe to embed in gnoweb via DataURI or MarkdownImage.
func Sparkline(points []int64, width, height int, strokeHex string) string {
	if width < 120 {
		width = 120
	}
	if height < 48 {
		height = 48
	}
	if strokeHex == "" {
		strokeHex = ColorYes
	}

	padX := 12
	padY := 10
	plotW := width - padX*2
	plotH := height - padY*2
	midY := padY + plotH/2

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	sb.WriteString(strconv.Itoa(width))
	sb.WriteString(`" height="`)
	sb.WriteString(strconv.Itoa(height))
	sb.WriteString(`" viewBox="0 0 `)
	sb.WriteString(strconv.Itoa(width))
	sb.WriteString(` `)
	sb.WriteString(strconv.Itoa(height))
	sb.WriteString(`">`)

	// Paper surface + hairline frame
	sb.WriteString(`<rect x="0.5" y="0.5" width="`)
	sb.WriteString(strconv.Itoa(width - 1))
	sb.WriteString(`" height="`)
	sb.WriteString(strconv.Itoa(height - 1))
	sb.WriteString(`" rx="4" fill="`)
	sb.WriteString(ColorPaper)
	sb.WriteString(`" stroke="`)
	sb.WriteString(ColorBorder)
	sb.WriteString(`"/>`)

	// 50% dashed reference axis
	sb.WriteString(`<line x1="`)
	sb.WriteString(strconv.Itoa(padX))
	sb.WriteString(`" y1="`)
	sb.WriteString(strconv.Itoa(midY))
	sb.WriteString(`" x2="`)
	sb.WriteString(strconv.Itoa(width - padX))
	sb.WriteString(`" y2="`)
	sb.WriteString(strconv.Itoa(midY))
	sb.WriteString(`" stroke="`)
	sb.WriteString(ColorMidline)
	sb.WriteString(`" stroke-dasharray="3 3" stroke-width="1"/>`)

	if len(points) == 0 {
		points = []int64{5000}
	}
	if len(points) == 1 {
		points = []int64{points[0], points[0]}
	}

	n := len(points)
	var coords strings.Builder
	lastX := padX
	lastY := midY
	for i, raw := range points {
		bps := clampBps(raw)
		x := padX + (i*plotW)/(n-1)
		y := padY + int((10000-bps)*int64(plotH)/10000)
		if i > 0 {
			coords.WriteByte(' ')
		}
		coords.WriteString(strconv.Itoa(x))
		coords.WriteByte(',')
		coords.WriteString(strconv.Itoa(y))
		lastX = x
		lastY = y
	}

	// Polyline trajectory
	sb.WriteString(`<polyline fill="none" stroke="`)
	sb.WriteString(strokeHex)
	sb.WriteString(`" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" points="`)
	sb.WriteString(coords.String())
	sb.WriteString(`"/>`)

	// Latest probability marker dot
	sb.WriteString(`<circle cx="`)
	sb.WriteString(strconv.Itoa(lastX))
	sb.WriteString(`" cy="`)
	sb.WriteString(strconv.Itoa(lastY))
	sb.WriteString(`" r="3.5" fill="`)
	sb.WriteString(strokeHex)
	sb.WriteString(`" stroke="`)
	sb.WriteString(ColorPaper)
	sb.WriteString(`" stroke-width="1.5"/>`)

	sb.WriteString(`</svg>`)
	return sb.String()
}

// SplitBar renders a two-tone horizontal YES/NO probability bar as SVG.
func SplitBar(yesBps int64, width, height int) string {
	if width < 80 {
		width = 80
	}
	if height < 10 {
		height = 10
	}
	yesBps = clampBps(yesBps)
	yesW := int(yesBps * int64(width) / 10000)
	if yesW < 0 {
		yesW = 0
	}
	if yesW > width {
		yesW = width
	}
	noW := width - yesW

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	sb.WriteString(strconv.Itoa(width))
	sb.WriteString(`" height="`)
	sb.WriteString(strconv.Itoa(height))
	sb.WriteString(`" viewBox="0 0 `)
	sb.WriteString(strconv.Itoa(width))
	sb.WriteString(` `)
	sb.WriteString(strconv.Itoa(height))
	sb.WriteString(`">`)
	if yesW > 0 {
		sb.WriteString(`<rect x="0" y="0" width="`)
		sb.WriteString(strconv.Itoa(yesW))
		sb.WriteString(`" height="`)
		sb.WriteString(strconv.Itoa(height))
		sb.WriteString(`" fill="`)
		sb.WriteString(ColorYes)
		sb.WriteString(`"/>`)
	}
	if noW > 0 {
		sb.WriteString(`<rect x="`)
		sb.WriteString(strconv.Itoa(yesW))
		sb.WriteString(`" y="0" width="`)
		sb.WriteString(strconv.Itoa(noW))
		sb.WriteString(`" height="`)
		sb.WriteString(strconv.Itoa(height))
		sb.WriteString(`" fill="`)
		sb.WriteString(ColorNo)
		sb.WriteString(`"/>`)
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

// DataURI base64-encodes an SVG string into a gnoweb-compatible data URI.
// Base64 avoids Markdown parenthesis/hash escaping issues inside ![](...).
func DataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

// MarkdownImage wraps an SVG string as a gnoweb Markdown image tag.
func MarkdownImage(alt, svg string) string {
	cleanAlt := strings.ReplaceAll(alt, "]", "")
	cleanAlt = strings.ReplaceAll(cleanAlt, "[", "")
	return "![" + cleanAlt + "](" + DataURI(svg) + ")"
}

// SparklineText renders a compact Unicode sparkline fallback for CLI/text views.
func SparklineText(points []int64) string {
	blocks := []rune{'▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'}
	if len(points) == 0 {
		return "▄"
	}
	out := make([]rune, len(points))
	for i, raw := range points {
		bps := clampBps(raw)
		idx := int(bps * int64(len(blocks)-1) / 10000)
		out[i] = blocks[idx]
	}
	return string(out)
}

// SplitBarText renders a fixed-width Unicode YES/NO bar fallback.
func SplitBarText(yesBps int64, width int) string {
	if width < 4 {
		width = 10
	}
	yesBps = clampBps(yesBps)
	filled := int((yesBps*int64(width) + 5000) / 10000)
	if filled < 0 {
		filled = 0
	}
	if filled > width {
		filled = width
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled)
}

func clampBps(v int64) int64 {
	if v < 0 {
		return 0
	}
	if v > 10000 {
		return 10000
	}
	return v
}
