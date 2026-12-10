package dontbreakit

import (
	"encoding/base64"
	"strconv"
)

// The pictures are SVGs built on chain. Only numbers go into them, never text
// that a user typed.

const (
	ink   = "#10231d"
	dim   = "#2b4a40"
	mint  = "#5fd3a4"
	white = "#ffffff"
	soft  = "#a9c9bd"
)

// Every member of a circle has a color, bright once confirmed and faint before that.
var (
	bright = []string{"#5fd3a4", "#f2c66d", "#7cb8f2", "#f2938c", "#b79cf2", "#8fe0e6", "#d8e072", "#f2a8d4"}
	faint  = []string{"#3d8068", "#8f7b4c", "#4d7191", "#91605b", "#6f6091", "#568a8e", "#828747", "#916880"}
)

// banner is the picture on the home page.
func banner() string {
	return image("Linked rings. One habit, your people, one streak.", 240,
		rings(300, 120, bright[:3])+
			text(340, 110, 50, 700, white, "One habit. Your people.")+
			text(340, 174, 50, 700, mint, "One streak."))
}

// streakCard shows the streak. Each ring is one person: it glows faintly once they
// check in today, and fully once someone confirms it.
func streakCard(now, standing Circle) string {
	label := "days together"
	if standing.Streak == 1 {
		label = "day together"
	}
	body := text(60, 152, 120, 700, white, strconv.Itoa(standing.Streak))
	body += text(64, 204, 32, 400, soft, label)

	var colors []string
	for i, m := range now.Members {
		switch now.Today.stateOf(m.Who) {
		case absent:
			colors = append(colors, dim)
		case confirmed:
			colors = append(colors, bright[i])
		default:
			colors = append(colors, faint[i])
		}
	}
	body += rings(896, 124, colors)

	done := standing.Streak % shieldEvery
	if standing.Streak > 0 && done == 0 {
		done = shieldEvery
	}
	for i := 0; i < shieldEvery; i++ {
		color := dim
		if i < done {
			color = mint
		}
		body += `<rect x="` + strconv.Itoa(64+i*120) + `" y="248" width="108" height="14" rx="7" fill="` + color + `"/>`
	}
	return image(strconv.Itoa(standing.Streak)+" "+label, 310, body)
}

func image(alt string, height int, body string) string {
	h := strconv.Itoa(height)
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="960" height="` + h + `" viewBox="0 0 960 ` + h + `">` +
		`<rect width="960" height="` + h + `" rx="24" fill="` + ink + `"/>` + body + `</svg>`
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func text(x, y, size, weight int, color, s string) string {
	return `<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" font-size="` + strconv.Itoa(size) +
		`" font-weight="` + strconv.Itoa(weight) + `" fill="` + color +
		`" font-family="system-ui,-apple-system,Segoe UI,Roboto,sans-serif">` + s + `</text>`
}

// rings draws a chain of linked rings that ends at right, shrunk to fit 420 wide.
func rings(right, y int, colors []string) string {
	const step = 76 // from one ring's middle to the next; a ring is 130 wide
	width := 130 + step*(len(colors)-1)
	percent := 100
	if width > 420 {
		percent = 42000 / width
	}
	out := `<g transform="translate(` + strconv.Itoa(right-width*percent/100) + ` ` + strconv.Itoa(y) +
		`) scale(` + strconv.Itoa(percent/100) + `.` + twoDigits(percent%100) + `) translate(65 0)" fill="none" stroke-width="14">`
	for i, color := range colors {
		out += `<circle cx="` + strconv.Itoa(i*step) + `" r="58" stroke="` + color + `"/>`
	}
	// Where two rings cross, the left one passes over at the top and the right one at the bottom.
	over := func(gap, d, color string) string {
		return `<path d="` + gap + `" stroke="` + ink + `" stroke-width="28"/><path d="` + d + `" stroke="` + color + `" stroke-width="14"/>`
	}
	for i := 0; i+1 < len(colors); i++ {
		out += `<g transform="translate(` + strconv.Itoa(i*step+step/2) + `)">` +
			over("M-20.1 -55.2A58 58 0 0 1 14.1 -25.4", "M-31.9 -57.7A58 58 0 0 1 18.3 -14.0", colors[i]) +
			over("M20.1 55.2A58 58 0 0 1 -14.1 25.4", "M31.9 57.7A58 58 0 0 1 -18.3 14.0", colors[i+1]) + `</g>`
	}
	return out + `</g>`
}

func twoDigits(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

// calendar shows the last four weeks, two to a row.
func calendar(recent string) string {
	body, counted := "", 0
	for i := 0; i < maxRecent; i++ {
		color := "#1b362e"
		if i < len(recent) {
			switch recent[i : i+1] {
			case dayCounted:
				color = mint
				counted++
			case daySaved:
				color = bright[1]
			case dayMissed:
				color = "#b5645c"
			}
		}
		x, y := 60+(i%14)*61, 30+(i/14)*61
		body += `<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="48" height="48" rx="12" fill="` + color + `"/>`
	}
	return image(strconv.Itoa(counted)+" of the last "+strconv.Itoa(len(recent))+" days counted", 170, body)
}

// medals shows all badges. The ones that were earned are bright.
func medals(p Person) string {
	body := ""
	for i, b := range badges {
		color, label, fill := dim, "#5d7d71", "#132a23"
		if p.has(b.ID) {
			color, label, fill = bright[i], white, "#1b3b31"
		}
		x, y := 120+(i%4)*240, 100+(i/4)*220
		body += `<g transform="translate(` + strconv.Itoa(x) + ` ` + strconv.Itoa(y) + `)" text-anchor="middle" font-weight="700" font-family="system-ui,-apple-system,Segoe UI,Roboto,sans-serif">` +
			`<circle r="62" fill="` + fill + `" stroke="` + color + `" stroke-width="12"/>` +
			`<g fill="` + color + `">` + symbol(b) + `</g>` +
			`<text y="108" font-size="30" fill="` + label + `">` + b.Name + `</text></g>`
	}
	return image(strconv.Itoa(len(p.Badges))+" of "+strconv.Itoa(len(badges))+" badges earned", 460, body)
}

// symbol draws the inside of a badge.
func symbol(b badge) string {
	switch b.ID {
	case "comeback":
		// A round arrow.
		return `<path d="M-28.700 -8A25 25 0 1 1 -24 12L-17.500 8.500A17.500 17.500 0 1 0 -19.500 -6L-11 -3.500L-27 10L-37 -9Z"/>`
	case "big-circle":
		out := ""
		for _, at := range []string{`cy="-25"`, `cx="24" cy="-8"`, `cx="15" cy="20"`, `cx="-15" cy="20"`, `cx="-24" cy="-8"`} {
			out += `<circle ` + at + ` r="8"/>`
		}
		return out
	case "challenger":
		return `<path d="M0 -32L7.400 -10.200L30.400 -9.900L12 3.900L18.800 25.900L0 12.600L-18.800 25.900L-12 3.900L-30.400 -9.900L-7.400 -10.200Z"/>`
	}
	return `<text y="16" font-size="44">` + strconv.Itoa(b.Run) + `</text>`
}
