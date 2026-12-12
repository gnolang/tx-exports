package uhodl

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"
)

// SVG pictures for gnoweb pages. gnoweb shows data:image/svg+xml images, so
// every picture is drawn by the realm itself from live state: no server, no
// indexer.

func svgImage(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// lockRing draws a goal as a ring: the outer arc is progress towards the
// target (or towards the end of the term for a plan), the inner arc is the
// time that has passed in the lock.
func lockRing(g *Goal, now time.Time) string {
	saved := int64(0)
	if g.Plan != 0 {
		saved = 100
	} else {
		saved = percent(g)
	}
	elapsed := int64(100)
	term := g.UnlockAt.Sub(g.CreatedAt)
	if term > 0 && now.Before(g.UnlockAt) {
		elapsed = int64(now.Sub(g.CreatedAt) * 100 / term)
	}
	if elapsed < 0 {
		elapsed = 0
	}
	color := "#f59e0b"
	label := "locked"
	switch {
	case g.Status == Withdrawn:
		color, label = "#16a34a", "kept"
	case g.Status == Broken:
		color, label = "#dc2626", "broken"
	case !now.Before(g.UnlockAt):
		color, label = "#16a34a", "unlocked"
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="220" height="220" viewBox="0 0 220 220">`)
	b.WriteString(`<rect width="220" height="220" rx="24" fill="#111827"/>`)
	b.WriteString(arc(110, 110, 84, 14, saved, color, "#1f2937"))
	b.WriteString(arc(110, 110, 62, 8, elapsed, "#60a5fa", "#1f2937"))
	b.WriteString(`<text x="110" y="104" text-anchor="middle" font-family="sans-serif" font-size="26" font-weight="700" fill="#f9fafb">` +
		xmlEscape(shortGnot(g.Balance)) + `</text>`)
	b.WriteString(`<text x="110" y="128" text-anchor="middle" font-family="sans-serif" font-size="13" fill="#9ca3af">` + label + ` · ` +
		strconv.FormatInt(elapsed, 10) + `% of time</text>`)
	b.WriteString(`</svg>`)
	return svgImage("lock ring", b.String())
}

// arc draws a ring of radius r filled to pct percent, starting at the top.
func arc(cx, cy, r, w int, pct int64, color, track string) string {
	if pct > 100 {
		pct = 100
	}
	if pct < 0 {
		pct = 0
	}
	// circumference in hundredths, so the dash array stays an integer.
	circ := int64(2 * 314159 * r / 1000) // ×100
	dash := circ * pct / 100
	c := strconv.Itoa
	return `<circle cx="` + c(cx) + `" cy="` + c(cy) + `" r="` + c(r) + `" fill="none" stroke="` + track + `" stroke-width="` + c(w) + `"/>` +
		`<circle cx="` + c(cx) + `" cy="` + c(cy) + `" r="` + c(r) + `" fill="none" stroke="` + color + `" stroke-width="` + c(w) +
		`" stroke-linecap="round" stroke-dasharray="` + hundredths(dash) + ` ` + hundredths(circ) +
		`" transform="rotate(-90 ` + c(cx) + ` ` + c(cy) + `)"/>`
}

func hundredths(v int64) string {
	s := strconv.FormatInt(v/100, 10)
	r := v % 100
	if r < 10 {
		return s + ".0" + strconv.FormatInt(r, 10)
	}
	return s + "." + strconv.FormatInt(r, 10)
}

// proofCard draws a saver's Proof of HODL as a badge.
func proofCard(owner address) string {
	conv := Conviction(owner)
	tier := tierFor(conv)
	kept, broken, _, _ := Record(owner)
	locked := LockedFor(owner, 0)

	bg, fg := "#1f2937", "#9ca3af"
	switch tier {
	case "diamond":
		bg, fg = "#0e7490", "#cffafe"
	case "gold":
		bg, fg = "#a16207", "#fef3c7"
	case "silver":
		bg, fg = "#475569", "#e2e8f0"
	case "bronze":
		bg, fg = "#9a3412", "#ffedd5"
	}
	title := "PROOF OF HODL"
	t := strings.ToUpper(tier)
	if t == "" {
		t = "NO TIER YET"
	}
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="420" height="180" viewBox="0 0 420 180">`)
	b.WriteString(`<rect width="420" height="180" rx="20" fill="#111827"/>`)
	b.WriteString(`<rect x="0" y="0" width="420" height="44" rx="20" fill="` + bg + `"/><rect x="0" y="24" width="420" height="20" fill="` + bg + `"/>`)
	b.WriteString(`<text x="20" y="29" font-family="sans-serif" font-size="15" font-weight="700" fill="` + fg + `">🔒 ` + title + `</text>`)
	b.WriteString(`<text x="400" y="29" text-anchor="end" font-family="sans-serif" font-size="15" font-weight="700" fill="` + fg + `">` + t + `</text>`)
	b.WriteString(`<text x="20" y="72" font-family="monospace" font-size="13" fill="#9ca3af">` + xmlEscape(shortAddr(owner)) + `</text>`)
	stat := func(x int, big, small string) {
		b.WriteString(`<text x="` + strconv.Itoa(x) + `" y="118" font-family="sans-serif" font-size="24" font-weight="700" fill="#f9fafb">` + xmlEscape(big) + `</text>`)
		b.WriteString(`<text x="` + strconv.Itoa(x) + `" y="140" font-family="sans-serif" font-size="12" fill="#9ca3af">` + small + `</text>`)
	}
	stat(20, shortGnot(locked), "locked now")
	stat(150, strconv.FormatInt(conv, 10), "GNOT-days promised")
	stat(300, strconv.Itoa(kept)+" / "+strconv.Itoa(broken), "kept / broken")
	b.WriteString(`<text x="20" y="166" font-family="sans-serif" font-size="11" fill="#6b7280">read live on chain: uhodl.Conviction(addr)</text>`)
	b.WriteString(`</svg>`)
	return svgImage("Proof of HODL", b.String())
}

// shortGnot formats ugnot as GNOT with at most one decimal, e.g. "12.5 GNOT".
func shortGnot(u int64) string {
	whole := u / UgnotPerGnot
	tenth := (u % UgnotPerGnot) / (UgnotPerGnot / 10)
	s := strconv.FormatInt(whole, 10)
	if tenth != 0 {
		s += "." + strconv.FormatInt(tenth, 10)
	}
	return s + " GNOT"
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}
