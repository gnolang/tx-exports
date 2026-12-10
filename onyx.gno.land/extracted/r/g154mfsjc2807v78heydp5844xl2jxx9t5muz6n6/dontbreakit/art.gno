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
	gold  = "#f2c66d"
	white = "#ffffff"
	soft  = "#a9c9bd"
)

// banner is the picture on the home page.
func banner() string {
	return image("Two linked rings. One habit, two people, one streak.", 240,
		rings(170, 120, mint, gold)+
			text(320, 110, 50, 700, white, "One habit. Two people.")+
			text(320, 174, 50, 700, mint, "One streak."))
}

// streakCard shows the streak. Each ring is one person: it glows faintly once they
// check in today, and fully once their friend confirms it.
func streakCard(p Pact) string {
	left := glow(p.Today.A, "#3d8068", mint)
	right := glow(p.Today.B, "#8f7b4c", gold)
	label := "days together"
	if p.Streak == 1 {
		label = "day together"
	}
	body := text(60, 152, 120, 700, white, strconv.Itoa(p.Streak))
	body += text(64, 204, 32, 400, soft, label)
	body += rings(790, 124, left, right)

	done := p.Streak % shieldEvery
	if p.Streak > 0 && done == 0 {
		done = shieldEvery
	}
	for i := 0; i < shieldEvery; i++ {
		color := dim
		if i < done {
			color = mint
		}
		body += `<rect x="` + strconv.Itoa(64+i*120) + `" y="248" width="108" height="14" rx="7" fill="` + color + `"/>`
	}
	return image(strconv.Itoa(p.Streak)+" "+label, 310, body)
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

func glow(m mark, faint, full string) string {
	if m.Confirmed {
		return full
	}
	if m.In {
		return faint
	}
	return dim
}

// rings draws two linked rings: the left one passes over at the top, the right one at the bottom.
func rings(x, y int, left, right string) string {
	// over redraws a piece of a ring on top of the other one, with a gap around it.
	over := func(gap, d, color string) string {
		return `<path d="` + gap + `" stroke="` + ink + `" stroke-width="28"/><path d="` + d + `" stroke="` + color + `" stroke-width="14"/>`
	}
	return `<g transform="translate(` + strconv.Itoa(x) + ` ` + strconv.Itoa(y) + `)" fill="none" stroke-width="14">` +
		`<circle cx="-38" r="58" stroke="` + left + `"/><circle cx="38" r="58" stroke="` + right + `"/>` +
		over("M-20.1 -55.2A58 58 0 0 1 14.1 -25.4", "M-31.9 -57.7A58 58 0 0 1 18.3 -14.0", left) +
		over("M20.1 55.2A58 58 0 0 1 -14.1 25.4", "M31.9 57.7A58 58 0 0 1 -18.3 14.0", right) + `</g>`
}
