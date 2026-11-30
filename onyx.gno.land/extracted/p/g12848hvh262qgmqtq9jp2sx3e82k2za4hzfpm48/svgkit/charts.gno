package svgkit

import (
	"strconv"
	"strings"
)

// BarItem represents a single horizontal bar entry in BarChart.
type BarItem struct {
	Label string
	Value int64
	Color string
}

const (
	chartBgColor     = "#0f172a"
	chartBorderColor = "#1e293b"
	chartTrackColor  = "#1e293b"
	chartTitleColor  = "#f8fafc"
	chartLabelColor  = "#cbd5e1"
	chartMutedColor  = "#94a3b8"
	chartFontFamily  = "ui-sans-serif,system-ui,-apple-system,sans-serif"
	chartMonoFamily  = "ui-monospace,SFMono-Regular,Menlo,monospace"
)

var defaultBarColors = [6]string{
	"#38bdf8",
	"#34d399",
	"#a78bfa",
	"#fbbf24",
	"#fb7185",
	"#22d3ee",
}

// BarChart renders a dark-themed horizontal bar chart SVG using pure integer
// math. Empty slices and all-zero datasets are handled gracefully.
func BarChart(title string, items []BarItem, width int) string {
	if width <= 0 {
		width = 480
	} else if width < 260 {
		width = 260
	}

	const (
		padX      = 16
		padTop    = 16
		padBottom = 16
		rowStep   = 32
		barHeight = 16
	)

	escapedTitle := EscapeXML(title)
	headerH := 0
	if escapedTitle != "" {
		headerH = 30
	}

	if len(items) == 0 {
		totalH := padTop + headerH + 44 + padBottom
		wStr := strconv.Itoa(width)
		hStr := strconv.Itoa(totalH)

		var b strings.Builder
		b.Grow(512)
		b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
		b.WriteString(wStr)
		b.WriteString(`" height="`)
		b.WriteString(hStr)
		b.WriteString(`" viewBox="0 0 `)
		b.WriteString(wStr)
		b.WriteByte(' ')
		b.WriteString(hStr)
		b.WriteString(`" role="img">`)
		b.WriteString(`<rect x="0" y="0" width="`)
		b.WriteString(wStr)
		b.WriteString(`" height="`)
		b.WriteString(hStr)
		b.WriteString(`" rx="8" fill="`)
		b.WriteString(chartBgColor)
		b.WriteString(`" stroke="`)
		b.WriteString(chartBorderColor)
		b.WriteString(`" stroke-width="1"/>`)
		if escapedTitle != "" {
			b.WriteString(`<text x="`)
			b.WriteString(strconv.Itoa(padX))
			b.WriteString(`" y="`)
			b.WriteString(strconv.Itoa(padTop + 14))
			b.WriteString(`" fill="`)
			b.WriteString(chartTitleColor)
			b.WriteString(`" font-family="`)
			b.WriteString(chartFontFamily)
			b.WriteString(`" font-size="14" font-weight="600">`)
			b.WriteString(escapedTitle)
			b.WriteString(`</text>`)
		}
		b.WriteString(`<text x="`)
		b.WriteString(strconv.Itoa(width / 2))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(padTop + headerH + 24))
		b.WriteString(`" text-anchor="middle" fill="`)
		b.WriteString(chartMutedColor)
		b.WriteString(`" font-family="`)
		b.WriteString(chartFontFamily)
		b.WriteString(`" font-size="12">No data available</text>`)
		b.WriteString(`</svg>`)
		return b.String()
	}

	var maxVal int64
	for i := 0; i < len(items); i++ {
		if items[i].Value > maxVal {
			maxVal = items[i].Value
		}
	}

	labelW := (width * 28) / 100
	if labelW < 84 {
		labelW = 84
	} else if labelW > 140 {
		labelW = 140
	}

	valueW := 72
	barX := padX + labelW + 8
	barAreaW := width - barX - valueW - padX - 8
	if barAreaW < 40 {
		barAreaW = 40
	}

	totalH := padTop + headerH + len(items)*rowStep + padBottom
	wStr := strconv.Itoa(width)
	hStr := strconv.Itoa(totalH)
	barXStr := strconv.Itoa(barX)
	barAreaWStr := strconv.Itoa(barAreaW)
	barHStr := strconv.Itoa(barHeight)
	valXStr := strconv.Itoa(width - padX)

	var b strings.Builder
	b.Grow(512 + len(items)*256)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(wStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" viewBox="0 0 `)
	b.WriteString(wStr)
	b.WriteByte(' ')
	b.WriteString(hStr)
	b.WriteString(`" role="img">`)
	b.WriteString(`<rect x="0" y="0" width="`)
	b.WriteString(wStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" rx="8" fill="`)
	b.WriteString(chartBgColor)
	b.WriteString(`" stroke="`)
	b.WriteString(chartBorderColor)
	b.WriteString(`" stroke-width="1"/>`)

	if escapedTitle != "" {
		b.WriteString(`<text x="`)
		b.WriteString(strconv.Itoa(padX))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(padTop + 14))
		b.WriteString(`" fill="`)
		b.WriteString(chartTitleColor)
		b.WriteString(`" font-family="`)
		b.WriteString(chartFontFamily)
		b.WriteString(`" font-size="14" font-weight="600">`)
		b.WriteString(escapedTitle)
		b.WriteString(`</text>`)
	}

	for i := 0; i < len(items); i++ {
		item := items[i]
		rowY := padTop + headerH + i*rowStep
		barY := rowY + (rowStep-barHeight)/2
		textY := rowY + rowStep/2 + 4

		fallbackColor := defaultBarColors[i%len(defaultBarColors)]
		fillColor := sanitizeColor(item.Color, fallbackColor)

		barW := int(scaleInt64(item.Value, maxVal, int64(barAreaW)))
		if item.Value > 0 && barW == 0 {
			// Ensure positive non-zero values remain visible as a 2px sliver.
			barW = 2
		}

		// Category label
		b.WriteString(`<text x="`)
		b.WriteString(strconv.Itoa(padX))
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(textY))
		b.WriteString(`" fill="`)
		b.WriteString(chartLabelColor)
		b.WriteString(`" font-family="`)
		b.WriteString(chartFontFamily)
		b.WriteString(`" font-size="12">`)
		b.WriteString(EscapeXML(item.Label))
		b.WriteString(`</text>`)

		// Track background
		b.WriteString(`<rect x="`)
		b.WriteString(barXStr)
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(barY))
		b.WriteString(`" width="`)
		b.WriteString(barAreaWStr)
		b.WriteString(`" height="`)
		b.WriteString(barHStr)
		b.WriteString(`" rx="4" fill="`)
		b.WriteString(chartTrackColor)
		b.WriteString(`"/>`)

		// Filled bar
		if barW > 0 {
			b.WriteString(`<rect x="`)
			b.WriteString(barXStr)
			b.WriteString(`" y="`)
			b.WriteString(strconv.Itoa(barY))
			b.WriteString(`" width="`)
			b.WriteString(strconv.Itoa(barW))
			b.WriteString(`" height="`)
			b.WriteString(barHStr)
			b.WriteString(`" rx="4" fill="`)
			b.WriteString(fillColor)
			b.WriteString(`"/>`)
		}

		// Numeric value label
		b.WriteString(`<text x="`)
		b.WriteString(valXStr)
		b.WriteString(`" y="`)
		b.WriteString(strconv.Itoa(textY))
		b.WriteString(`" text-anchor="end" fill="`)
		b.WriteString(chartTitleColor)
		b.WriteString(`" font-family="`)
		b.WriteString(chartMonoFamily)
		b.WriteString(`" font-size="12">`)
		b.WriteString(strconv.FormatInt(item.Value, 10))
		b.WriteString(`</text>`)
	}

	b.WriteString(`</svg>`)
	return b.String()
}

// Sparkline renders a compact polyline trend chart SVG using pure integer math.
// Empty and single-point slices are rendered cleanly without divide-by-zero.
func Sparkline(values []int64, width, height int, strokeColor string) string {
	if width <= 0 {
		width = 160
	} else if width < 20 {
		width = 20
	}
	if height <= 0 {
		height = 40
	} else if height < 12 {
		height = 12
	}

	color := sanitizeColor(strokeColor, "#38bdf8")

	padX := 4
	if width < 24 {
		padX = 2
	}
	padY := 4
	if height < 16 {
		padY = 2
	}

	innerW := width - 2*padX
	innerH := height - 2*padY
	midY := height / 2

	wStr := strconv.Itoa(width)
	hStr := strconv.Itoa(height)

	var b strings.Builder
	b.Grow(384 + len(values)*12)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(wStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" viewBox="0 0 `)
	b.WriteString(wStr)
	b.WriteByte(' ')
	b.WriteString(hStr)
	b.WriteString(`" role="img">`)
	b.WriteString(`<rect x="0" y="0" width="`)
	b.WriteString(wStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" rx="4" fill="`)
	b.WriteString(chartBgColor)
	b.WriteString(`" stroke="`)
	b.WriteString(chartBorderColor)
	b.WriteString(`" stroke-width="1"/>`)

	if len(values) == 0 {
		b.WriteString(`<line x1="`)
		b.WriteString(strconv.Itoa(padX))
		b.WriteString(`" y1="`)
		b.WriteString(strconv.Itoa(midY))
		b.WriteString(`" x2="`)
		b.WriteString(strconv.Itoa(width - padX))
		b.WriteString(`" y2="`)
		b.WriteString(strconv.Itoa(midY))
		b.WriteString(`" stroke="#334155" stroke-width="1" stroke-dasharray="3,3"/>`)
		b.WriteString(`</svg>`)
		return b.String()
	}

	if len(values) == 1 {
		b.WriteString(`<line x1="`)
		b.WriteString(strconv.Itoa(padX))
		b.WriteString(`" y1="`)
		b.WriteString(strconv.Itoa(midY))
		b.WriteString(`" x2="`)
		b.WriteString(strconv.Itoa(width - padX))
		b.WriteString(`" y2="`)
		b.WriteString(strconv.Itoa(midY))
		b.WriteString(`" stroke="#334155" stroke-width="1"/>`)
		b.WriteString(`<circle cx="`)
		b.WriteString(strconv.Itoa(width / 2))
		b.WriteString(`" cy="`)
		b.WriteString(strconv.Itoa(midY))
		b.WriteString(`" r="3" fill="`)
		b.WriteString(color)
		b.WriteString(`"/>`)
		b.WriteString(`</svg>`)
		return b.String()
	}

	minVal := values[0]
	maxVal := values[0]
	for i := 1; i < len(values); i++ {
		if values[i] < minVal {
			minVal = values[i]
		}
		if values[i] > maxVal {
			maxVal = values[i]
		}
	}

	// Unsigned difference avoids signed int64 overflow across negative/positive ranges.
	span := uint64(maxVal) - uint64(minVal)
	denomX := len(values) - 1

	var points strings.Builder
	points.Grow(len(values) * 10)

	lastX := 0
	lastY := midY
	for i := 0; i < len(values); i++ {
		x := padX + (i*innerW)/denomX
		var y int
		if span == 0 {
			y = padY + innerH/2
		} else {
			offset := uint64(values[i]) - uint64(minVal)
			scaled := int(scaleUint64(offset, span, uint64(innerH)))
			y = padY + innerH - scaled
		}

		if i > 0 {
			points.WriteByte(' ')
		}
		points.WriteString(strconv.Itoa(x))
		points.WriteByte(',')
		points.WriteString(strconv.Itoa(y))

		lastX = x
		lastY = y
	}

	b.WriteString(`<polyline fill="none" stroke="`)
	b.WriteString(color)
	b.WriteString(`" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" points="`)
	b.WriteString(points.String())
	b.WriteString(`"/>`)
	b.WriteString(`<circle cx="`)
	b.WriteString(strconv.Itoa(lastX))
	b.WriteString(`" cy="`)
	b.WriteString(strconv.Itoa(lastY))
	b.WriteString(`" r="2" fill="`)
	b.WriteString(color)
	b.WriteString(`"/>`)
	b.WriteString(`</svg>`)

	return b.String()
}

// Badge renders a shields.io-style pill status badge SVG with escaped text and
// deterministic integer layout.
func Badge(label, value, color string) string {
	const (
		height      = 22
		radius      = 11
		leftBgColor = "#1e293b"
		charWidth   = 7
		segPadding  = 18
	)

	bgColor := sanitizeColor(color, "#0284c7")
	valTextColor := "#ffffff"
	if isLightHexColor(bgColor) {
		valTextColor = "#0f172a"
	}

	labelW := runeCount(label)*charWidth + segPadding
	if labelW < 24 {
		labelW = 24
	}
	valueW := runeCount(value)*charWidth + segPadding
	if valueW < 24 {
		valueW = 24
	}
	totalW := labelW + valueW

	escapedLabel := EscapeXML(label)
	escapedValue := EscapeXML(value)
	clipID := "pill-" + uint64ToHex(fnv1a64(label+"\x00"+value+"\x00"+bgColor))[:12]

	totalWStr := strconv.Itoa(totalW)
	hStr := strconv.Itoa(height)
	rStr := strconv.Itoa(radius)
	labelWStr := strconv.Itoa(labelW)
	valueWStr := strconv.Itoa(valueW)

	var b strings.Builder
	b.Grow(640)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(totalWStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" viewBox="0 0 `)
	b.WriteString(totalWStr)
	b.WriteByte(' ')
	b.WriteString(hStr)
	b.WriteString(`" role="img">`)
	b.WriteString(`<title>`)
	b.WriteString(escapedLabel)
	b.WriteString(`: `)
	b.WriteString(escapedValue)
	b.WriteString(`</title>`)
	b.WriteString(`<defs><clipPath id="`)
	b.WriteString(clipID)
	b.WriteString(`"><rect x="0" y="0" width="`)
	b.WriteString(totalWStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" rx="`)
	b.WriteString(rStr)
	b.WriteString(`"/></clipPath></defs>`)
	b.WriteString(`<g clip-path="url(#`)
	b.WriteString(clipID)
	b.WriteString(`)">`)
	b.WriteString(`<rect x="0" y="0" width="`)
	b.WriteString(labelWStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" fill="`)
	b.WriteString(leftBgColor)
	b.WriteString(`"/>`)
	b.WriteString(`<rect x="`)
	b.WriteString(labelWStr)
	b.WriteString(`" y="0" width="`)
	b.WriteString(valueWStr)
	b.WriteString(`" height="`)
	b.WriteString(hStr)
	b.WriteString(`" fill="`)
	b.WriteString(bgColor)
	b.WriteString(`"/>`)
	b.WriteString(`</g>`)
	b.WriteString(`<g text-anchor="middle" font-family="`)
	b.WriteString(chartFontFamily)
	b.WriteString(`" font-size="11" font-weight="600">`)
	b.WriteString(`<text x="`)
	b.WriteString(strconv.Itoa(labelW / 2))
	b.WriteString(`" y="15" fill="#f8fafc">`)
	b.WriteString(escapedLabel)
	b.WriteString(`</text>`)
	b.WriteString(`<text x="`)
	b.WriteString(strconv.Itoa(labelW + valueW/2))
	b.WriteString(`" y="15" fill="`)
	b.WriteString(valTextColor)
	b.WriteString(`">`)
	b.WriteString(escapedValue)
	b.WriteString(`</text>`)
	b.WriteString(`</g></svg>`)

	return b.String()
}

func scaleInt64(val, maxVal, target int64) int64 {
	if val <= 0 || maxVal <= 0 || target <= 0 {
		return 0
	}
	if val >= maxVal {
		return target
	}
	const maxInt64 int64 = 0x7fffffffffffffff
	if val > maxInt64/target {
		denom := maxVal / target
		if denom <= 0 {
			return target
		}
		res := val / denom
		if res > target {
			return target
		}
		return res
	}
	return (val * target) / maxVal
}

func scaleUint64(val, maxVal, target uint64) uint64 {
	if val == 0 || maxVal == 0 || target == 0 {
		return 0
	}
	if val >= maxVal {
		return target
	}
	const maxUint64 uint64 = 0xffffffffffffffff
	if val > maxUint64/target {
		denom := maxVal / target
		if denom == 0 {
			return target
		}
		res := val / denom
		if res > target {
			return target
		}
		return res
	}
	return (val * target) / maxVal
}
