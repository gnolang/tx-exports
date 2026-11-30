package svgkit

import (
	"strconv"
	"strings"
)

const (
	defaultIdenticonSize = 64
	identiconBgColor     = "#0f172a"
	identiconBorderColor = "#1e293b"
)

var identiconPalette = [16]string{
	"#38bdf8", // sky
	"#22d3ee", // cyan
	"#34d399", // emerald
	"#4ade80", // green
	"#a3e635", // lime
	"#facc15", // yellow
	"#fbbf24", // amber
	"#fb923c", // orange
	"#f87171", // red
	"#fb7185", // rose
	"#f472b6", // pink
	"#e879f9", // fuchsia
	"#c084fc", // purple
	"#a78bfa", // violet
	"#818cf8", // indigo
	"#60a5fa", // blue
}

// Identicon deterministically hashes addr with 64-bit FNV-1a and renders a
// horizontally symmetric 5x5 geometric identicon SVG on a #0f172a background.
func Identicon(addr string, size int) string {
	if size <= 0 {
		size = defaultIdenticonSize
	}

	h := fnv1a64(addr)
	fg := identiconPalette[int(h&0x0f)]
	patternBits := h >> 4

	var grid [5][3]bool
	filled := 0
	bitIdx := uint(0)
	for row := 0; row < 5; row++ {
		for col := 0; col < 3; col++ {
			if (patternBits & (uint64(1) << bitIdx)) != 0 {
				grid[row][col] = true
				filled++
			}
			bitIdx++
		}
	}

	// Ensure the identicon is never blank even if all 15 pattern bits are zero.
	if filled == 0 {
		grid[2][2] = true
		grid[1][1] = true
		grid[3][1] = true
	}

	sizeStr := strconv.Itoa(size)
	title := "Identicon"
	if addr != "" {
		title = EscapeXML(addr)
	}

	// Fixed integer coordinate grid: 10px margin + 5 * 10px cells + 10px margin = 70x70.
	const (
		margin   = 10
		cellSize = 10
	)

	var b strings.Builder
	b.Grow(1024)
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	b.WriteString(sizeStr)
	b.WriteString(`" height="`)
	b.WriteString(sizeStr)
	b.WriteString(`" viewBox="0 0 70 70" role="img">`)
	b.WriteString(`<title>`)
	b.WriteString(title)
	b.WriteString(`</title>`)
	b.WriteString(`<rect x="0" y="0" width="70" height="70" rx="10" fill="`)
	b.WriteString(identiconBgColor)
	b.WriteString(`"/>`)
	b.WriteString(`<rect x="1" y="1" width="68" height="68" rx="9" fill="none" stroke="`)
	b.WriteString(identiconBorderColor)
	b.WriteString(`" stroke-width="2"/>`)

	for row := 0; row < 5; row++ {
		yStr := strconv.Itoa(margin + row*cellSize)
		for col := 0; col < 3; col++ {
			if !grid[row][col] {
				continue
			}
			xLeft := strconv.Itoa(margin + col*cellSize)
			writeIdenticonCell(&b, xLeft, yStr, fg)
			if col != 2 {
				xRight := strconv.Itoa(margin + (4-col)*cellSize)
				writeIdenticonCell(&b, xRight, yStr, fg)
			}
		}
	}

	b.WriteString(`</svg>`)
	return b.String()
}

func writeIdenticonCell(b *strings.Builder, x, y, fill string) {
	b.WriteString(`<rect x="`)
	b.WriteString(x)
	b.WriteString(`" y="`)
	b.WriteString(y)
	b.WriteString(`" width="10" height="10" rx="1" fill="`)
	b.WriteString(fill)
	b.WriteString(`"/>`)
}

// fnv1a64 computes a deterministic 64-bit FNV-1a hash with an integer avalanche
// finalizer for uniform visual distribution across similar addresses.
func fnv1a64(s string) uint64 {
	const (
		offset64 uint64 = 14695981039346656037
		prime64  uint64 = 1099511628211
		mix1     uint64 = 0xff51afd7ed558ccd
		mix2     uint64 = 0xc4ceb9fe1a85ec53
	)

	h := offset64
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= prime64
	}

	h ^= h >> 33
	h *= mix1
	h ^= h >> 33
	h *= mix2
	h ^= h >> 33
	return h
}

func uint64ToHex(v uint64) string {
	var buf [16]byte
	for i := 15; i >= 0; i-- {
		buf[i] = hexUpper[v&0x0f]
		v >>= 4
	}
	return string(buf[:])
}
