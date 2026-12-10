package gage

import (
	"encoding/base64"
	"strconv"
	"time"
)

// Badge colours follow the brand tokens.
const (
	colIron    = "#12151A"
	colText    = "#E8ECF1"
	colEmber   = "#FF7A3D"
	colHeld    = "#3DDC97"
	colBroken  = "#F2445E"
	colExpire  = "#F5B83D"
	colPending = "#8A94A3"
)

// gnot formats ugnot as GNOT with up to two decimals, no trailing zeros.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	cents := (ugnot % 1_000_000) / 10_000
	s := withCommas(whole)
	if cents == 0 {
		return s
	}
	c := strconv.FormatInt(cents, 10)
	if cents < 10 {
		c = "0" + c
	}
	if c[1] == '0' {
		c = c[:1]
	}
	return s + "." + c
}

func withCommas(n int64) string {
	s := strconv.FormatInt(n, 10)
	out := ""
	for len(s) > 3 {
		out = "," + s[len(s)-3:] + out
		s = s[:len(s)-3]
	}
	return s + out
}

// badgeText returns the right-hand text and colour of a claim's badge.
func badgeText(rec *claimRec) (string, string) {
	switch rec.state {
	case Pending:
		return "not staked yet", colPending
	case Broken:
		return gnot(rec.payout) + " GNOT · broken", colBroken
	case Held:
		return "held · " + i(rec.standing) + " standing", colHeld
	}
	days := (time.Now().Unix() - rec.openedTime) / 86400
	age := "unbroken " + i(days) + "d"
	if days < 1 {
		age = "unbroken"
	}
	return gnot(rec.pot) + " GNOT · " + age, colEmber
}

// BadgeSVG returns a standalone SVG badge for a claim, for READMEs.
func BadgeSVG(id uint64) string {
	label := "gage"
	text, col := "unknown claim", colPending
	if id > 0 && id <= uint64(len(claims)) {
		text, col = badgeText(claims[id-1])
	}
	lw := 46
	tw := textWidth(text) + 16
	w := lw + tw
	ws, lws := strconv.Itoa(w), strconv.Itoa(lw)
	return `<svg xmlns="http://www.w3.org/2000/svg" width="` + ws + `" height="20" role="img" aria-label="Gage: ` + text + `">` +
		`<title>Gage: ` + text + `</title>` +
		`<clipPath id="r"><rect width="` + ws + `" height="20" rx="4"/></clipPath>` +
		`<g clip-path="url(#r)">` +
		`<rect width="` + lws + `" height="20" fill="` + colIron + `"/>` +
		`<rect x="` + lws + `" width="` + strconv.Itoa(tw) + `" height="20" fill="` + col + `"/>` +
		`</g>` +
		`<g font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11" text-anchor="middle">` +
		`<text x="` + strconv.Itoa(lw/2) + `" y="14" fill="` + colText + `">` + label + `</text>` +
		`<text x="` + strconv.Itoa(lw+tw/2) + `" y="14" fill="#0B0D10">` + text + `</text>` +
		`</g></svg>`
}

// textWidth estimates the pixel width of s in 11px Verdana.
func textWidth(s string) int {
	w := 0
	for _, r := range s {
		switch {
		case r == ' ' || r == '.' || r == ',' || r == 'i' || r == 'l':
			w += 4
		case r == '·':
			w += 5
		case r >= 'A' && r <= 'Z':
			w += 8
		default:
			w += 7
		}
	}
	return w
}

func badgeImage(id uint64) string {
	return "![Gage badge](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(BadgeSVG(id))) + ")"
}
