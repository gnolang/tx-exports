package day100

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// The badge artwork. Each badge page on gno.land shows it as a 3D isometric
// SVG image that this realm draws itself, from its own data only: the badge's
// number, its holder's name and the day it was claimed. Nothing comes from
// outside the chain.

// keyPos and keyOpacity lay out the nine day keys of the Day 100 mark, on
// the same 32×32 grid as the logo, lightest first.
var (
	keyPos     = [3]string{"4.5", "13", "21.5"}
	keyOpacity = [9]string{"0.50", "0.56", "0.61", "0.67", "0.72", "0.78", "0.83", "0.89", "0.94"}

	extrudeLayers = [5][3]string{
		{"202.4", "185.2", "#030d0b"},
		{"201.8", "183.6", "#092620"},
		{"201.2", "182.0", "#14453b"},
		{"200.6", "180.4", "#2c465e"},
		{"200.0", "179.0", "#5e539e"},
	}
)

const (
	trackLeft  = 48  // x of Day 0 on the 100-day track
	trackWidth = 304 // Day 0 to Day 100
)

// badgeImage returns a badge's artwork as a data URI, ready for a markdown
// image on a gno.land page.
func badgeImage(serial int, name string, claimDay int, founding bool) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(badgeSVG(serial, name, claimDay, founding)))
}

// badgeSVG draws a 3D collector badge: a chamfered titanium slab with a
// recessed vault holding a 10×10 isometric Day-100 board (with the claim day
// extruded as a glowing crystal monolith), 3D extruded badge number, holder
// nameplate, backlit 100-day track, and embossed Founding seal.
func badgeSVG(serial int, name string, claimDay int, founding bool) string {
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="320" height="320" viewBox="0 0 400 400" font-family="Inter,ui-sans-serif,system-ui,-apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif">`)
	b.WriteString(`<defs>` +
		`<filter id="glS" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="2.5"/></filter>` +
		`<linearGradient id="edge" x1="0" y1="0" x2="1" y2="0">` +
		`<stop offset="0" stop-color="#0a261f"/><stop offset="0.18" stop-color="#3c8a74"/><stop offset="0.38" stop-color="#0a1c19"/>` +
		`<stop offset="0.62" stop-color="#171631"/><stop offset="0.84" stop-color="#6b5bb8"/><stop offset="1" stop-color="#17102f"/>` +
		`</linearGradient>` +
		`<linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="#11392e"/><stop offset="0.46" stop-color="#061411"/><stop offset="1" stop-color="#120d29"/>` +
		`</linearGradient>` +
		`<radialGradient id="mint" cx="0.14" cy="0.06" r="0.74"><stop offset="0" stop-color="#6cf0c8" stop-opacity="0.34"/><stop offset="1" stop-color="#6cf0c8" stop-opacity="0"/></radialGradient>` +
		`<radialGradient id="vio" cx="0.95" cy="0.92" r="0.72"><stop offset="0" stop-color="#8f7bff" stop-opacity="0.36"/><stop offset="1" stop-color="#8f7bff" stop-opacity="0"/></radialGradient>` +
		`<linearGradient id="bevel" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="#e8fff8" stop-opacity="0.78"/><stop offset="0.28" stop-color="#6cf0c8" stop-opacity="0.34"/>` +
		`<stop offset="0.62" stop-color="#ffffff" stop-opacity="0.08"/><stop offset="1" stop-color="#b9a8ff" stop-opacity="0.62"/>` +
		`</linearGradient>` +
		`<linearGradient id="vault" x1="0" y1="0" x2="0" y2="1">` +
		`<stop offset="0" stop-color="#020807" stop-opacity="0.92"/><stop offset="0.45" stop-color="#051310" stop-opacity="0.72"/><stop offset="1" stop-color="#0a0a1a" stop-opacity="0.88"/>` +
		`</linearGradient>` +
		`<linearGradient id="vrim" x1="0" y1="0" x2="0" y2="1">` +
		`<stop offset="0" stop-color="#000000" stop-opacity="0.85"/><stop offset="0.5" stop-color="#ffffff" stop-opacity="0.05"/><stop offset="1" stop-color="#9cf7da" stop-opacity="0.28"/>` +
		`</linearGradient>` +
		`<linearGradient id="glass" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="#ffffff" stop-opacity="0.13"/><stop offset="0.42" stop-color="#ffffff" stop-opacity="0.02"/><stop offset="1" stop-color="#ffffff" stop-opacity="0"/>` +
		`</linearGradient>` +
		`<linearGradient id="ink" x1="0" y1="0" x2="1" y2="0.42">` +
		`<stop offset="0" stop-color="#ffffff"/><stop offset="0.24" stop-color="#c6ffec"/><stop offset="0.56" stop-color="#6cf0c8"/><stop offset="1" stop-color="#c0afff"/>` +
		`</linearGradient>` +
		`<radialGradient id="key" cx="0.28" cy="0.16" r="1.15"><stop offset="0" stop-color="#f2fffb"/><stop offset="0.45" stop-color="#6cf0c8"/><stop offset="1" stop-color="#0e8f6b"/></radialGradient>` +
		`<radialGradient id="orb" cx="0.32" cy="0.28" r="0.72"><stop offset="0" stop-color="#ffffff"/><stop offset="0.38" stop-color="#9fffe0"/><stop offset="0.8" stop-color="#22c79a"/><stop offset="1" stop-color="#0a5442"/></radialGradient>` +
		`<linearGradient id="pilL" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#b8ffe8"/><stop offset="0.45" stop-color="#4de5b7"/><stop offset="1" stop-color="#0d6950"/></linearGradient>` +
		`<linearGradient id="pilR" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#d4c7ff"/><stop offset="0.5" stop-color="#7c63e6"/><stop offset="1" stop-color="#251a5c"/></linearGradient>` +
		`<clipPath id="cClip"><rect x="10" y="6" width="380" height="378" rx="34"/></clipPath>` +
		`<clipPath id="vClip"><rect x="24" y="78" width="352" height="190" rx="20"/></clipPath>` +
		`</defs>`)

	// 3D titanium slab chassis: contact shadow, 10px extruded bottom edge, and chamfered top face.
	b.WriteString(`<rect x="16" y="346" width="368" height="48" rx="24" fill="#000000" fill-opacity="0.68" filter="url(#glS)"/>` +
		`<rect x="10" y="16" width="380" height="378" rx="34" fill="url(#edge)"/>` +
		`<rect x="10.5" y="16.5" width="379" height="377" rx="33.5" fill="none" stroke="#000000" stroke-opacity="0.55" stroke-width="1"/>` +
		`<g clip-path="url(#cClip)">` +
		`<rect x="10" y="6" width="380" height="378" fill="url(#bg)"/>` +
		`<rect x="10" y="6" width="380" height="378" fill="url(#mint)"/>` +
		`<rect x="10" y="6" width="380" height="378" fill="url(#vio)"/>` +
		`<polygon points="10,6 258,6 122,384 10,384" fill="url(#glass)"/>` +
		`<rect x="24" y="78" width="352" height="190" rx="20" fill="url(#vault)"/>` +
		`<rect x="24.5" y="78.5" width="351" height="189" rx="19.5" fill="none" stroke="url(#vrim)" stroke-width="1.4"/>`)

	// Recessed 3D isometric prism vault.
	b.WriteString(`<g clip-path="url(#vClip)">` +
		`<ellipse cx="200" cy="176" rx="150" ry="72" fill="#5ef2c2" fill-opacity="0.09" filter="url(#glS)"/>` +
		`<ellipse cx="200" cy="166" rx="154" ry="48" fill="none" stroke="#8ff7d6" stroke-opacity="0.16" stroke-width="1.1" stroke-dasharray="4 7" transform="rotate(-7 200 166)"/>` +
		`<ellipse cx="200" cy="166" rx="134" ry="38" fill="none" stroke="#b9a8ff" stroke-opacity="0.14" stroke-width="1" transform="rotate(6 200 166)"/>` +
		`<polygon points="200,135 322,191 200,249 78,191" fill="#000000" fill-opacity="0.72" filter="url(#glS)"/>` +
		`<polygon points="78,168 200,224 200,238 78,182" fill="#0d3028" stroke="#6cf0c8" stroke-opacity="0.22" stroke-width="0.7"/>` +
		`<polygon points="200,224 322,168 322,182 200,238" fill="#161433" stroke="#b9a8ff" stroke-opacity="0.24" stroke-width="0.7"/>` +
		`<polygon points="200,112 322,168 200,224 78,168" fill="#061714" stroke="#8ff7d6" stroke-opacity="0.24" stroke-width="0.8"/>`)

	// Pure-integer isometric 10×10 Day-100 board.
	beaconDay := claimDay
	if beaconDay == 0 {
		beaconDay = 1
	}
	var pClaimTop, pRecentTop, pClaimL, pClaimR, pFutureTop strings.Builder
	hasBeacon := false
	br, bc := 0, 0
	for r := 0; r < 10; r++ {
		for c := 0; c < 10; c++ {
			d := r*10 + c + 1
			if beaconDay >= 1 && beaconDay <= 100 && d == beaconDay {
				hasBeacon = true
				br = r
				bc = c
				continue
			}
			tx := (2000 + (c-r)*122 + 5) / 10
			baseY := (1136 + (c+r)*56 + 5) / 10
			isClaimed := claimDay > 100 || (beaconDay >= 1 && d < beaconDay)
			if isClaimed {
				seed := (serial + r*3 + c*7) % 3
				if seed < 0 {
					seed += 3
				}
				h := 2 + seed
				ty := baseY - h
				top := "M" + strconv.Itoa(tx) + " " + strconv.Itoa(ty) + "l9 4-9 4-9-4z"
				if claimDay <= 100 && d > beaconDay-20 {
					pRecentTop.WriteString(top)
				} else {
					pClaimTop.WriteString(top)
				}
				hs := strconv.Itoa(h)
				pClaimL.WriteString("M" + strconv.Itoa(tx-9) + " " + strconv.Itoa(ty+4) + "l9 4v" + hs + "l-9-4z")
				pClaimR.WriteString("M" + strconv.Itoa(tx) + " " + strconv.Itoa(ty+8) + "l9-4v" + hs + "l-9 4z")
			} else {
				pFutureTop.WriteString("M" + strconv.Itoa(tx) + " " + strconv.Itoa(baseY) + "l9 4-9 4-9-4z")
			}
		}
	}
	if pFutureTop.Len() > 0 {
		b.WriteString(`<path d="` + pFutureTop.String() + `" fill="#ffffff" fill-opacity="0.06"/>`)
	}
	if pClaimL.Len() > 0 {
		b.WriteString(`<path d="` + pClaimL.String() + `" fill="#176953" fill-opacity="0.65"/>`)
	}
	if pClaimR.Len() > 0 {
		b.WriteString(`<path d="` + pClaimR.String() + `" fill="#2b245e" fill-opacity="0.65"/>`)
	}
	if pClaimTop.Len() > 0 {
		b.WriteString(`<path d="` + pClaimTop.String() + `" fill="#4de0b4" fill-opacity="0.22"/>`)
	}
	if pRecentTop.Len() > 0 {
		b.WriteString(`<path d="` + pRecentTop.String() + `" fill="#8ff7d6" fill-opacity="0.44"/>`)
	}

	// Extruded 3D crystal monolith marking the exact claim day.
	if hasBeacon {
		const bh = 32
		bx := (2000 + (bc-br)*122 + 5) / 10
		by := (1136 + (bc+br)*56 + 5) / 10
		ty := by - bh
		bxs := strconv.Itoa(bx)
		bxL := strconv.Itoa(bx - 10)
		bxR := strconv.Itoa(bx + 10)
		by5 := strconv.Itoa(by + 5)
		by10 := strconv.Itoa(by + 10)
		ty0 := strconv.Itoa(ty)
		ty5 := strconv.Itoa(ty + 5)
		ty10 := strconv.Itoa(ty + 10)
		tyTop := strconv.Itoa(ty - 31)

		b.WriteString(`<ellipse cx="` + bxs + `" cy="` + by5 + `" rx="24" ry="12" fill="#6cf0c8" fill-opacity="0.42" filter="url(#glS)"/>` +
			`<polygon points="` + bxL + `,` + ty5 + ` ` + bxR + `,` + ty5 + ` ` + bxR + `,` + tyTop + ` ` + bxL + `,` + tyTop + `" fill="#9fffe0" fill-opacity="0.16" filter="url(#glS)"/>` +
			`<polygon points="` + bxL + `,` + ty5 + ` ` + bxs + `,` + ty10 + ` ` + bxs + `,` + by10 + ` ` + bxL + `,` + by5 + `" fill="url(#pilL)"/>` +
			`<polygon points="` + bxs + `,` + ty10 + ` ` + bxR + `,` + ty5 + ` ` + bxR + `,` + by5 + ` ` + bxs + `,` + by10 + `" fill="url(#pilR)"/>` +
			`<polygon points="` + bxs + `,` + ty0 + ` ` + bxR + `,` + ty5 + ` ` + bxs + `,` + ty10 + ` ` + bxL + `,` + ty5 + `" fill="#f4fffb"/>` +
			`<line x1="` + bxs + `" y1="` + ty10 + `" x2="` + bxs + `" y2="` + by10 + `" stroke="#ffffff" stroke-opacity="0.82" stroke-width="1"/>`)
	}

	// 3D extruded serial number, smaller as it gets longer.
	num := "#" + strconv.Itoa(serial)
	size := "106"
	switch {
	case len(num) >= 6:
		size = "68"
	case len(num) == 5:
		size = "84"
	case len(num) == 4:
		size = "88"
	}
	shRx := "58"
	if len(num) >= 4 {
		shRx = "82"
	}
	b.WriteString(`<ellipse cx="200" cy="192" rx="` + shRx + `" ry="10" fill="#000000" fill-opacity="0.62" filter="url(#glS)"/>`)
	for _, layer := range extrudeLayers {
		b.WriteString(`<text x="` + layer[0] + `" y="` + layer[1] + `" font-size="` + size + `" font-weight="800" letter-spacing="-4" fill="` + layer[2] + `" text-anchor="middle">` + num + `</text>`)
	}
	b.WriteString(`<text x="200" y="178" font-size="` + size + `" font-weight="800" letter-spacing="-4" fill="url(#ink)" stroke="#ffffff" stroke-opacity="0.36" stroke-width="0.9" text-anchor="middle">` + num + `</text>`)
	b.WriteString(`</g>`)

	// Tactile 3D Day 100 mark: nine day keys on a raised mint keycap.
	b.WriteString(`<g transform="translate(28 24) scale(1.18)">` +
		`<rect x="0" y="3.5" width="32" height="32" rx="8.5" fill="#064736"/>` +
		`<rect width="32" height="32" rx="8.5" fill="url(#key)"/>` +
		`<rect x="0.8" y="0.8" width="30.4" height="30.4" rx="7.8" fill="none" stroke="#ffffff" stroke-opacity="0.52" stroke-width="1"/>`)
	for i, op := range keyOpacity {
		b.WriteString(`<rect x="` + keyPos[i%3] + `" y="` + keyPos[i/3] + `" width="6" height="6" rx="1.9" fill="#03261c" opacity="` + op + `"/>`)
	}
	b.WriteString(`</g>` +
		`<text x="76" y="45" font-size="21" font-weight="700" letter-spacing="-0.4" fill="#f3fffb">Day 100</text>` +
		`<text x="76" y="60" font-size="9.5" font-weight="600" letter-spacing="1.6" fill="#6cf0c8" fill-opacity="0.88">ON-CHAIN GENESIS</text>` +
		`<text x="372" y="41" font-size="10.5" font-weight="600" letter-spacing="1.1" fill="#dffff4" fill-opacity="0.72" text-anchor="end">first 100 days</text>` +
		`<text x="372" y="57" font-size="10.5" font-weight="600" letter-spacing="0.8" fill="#b9a8ff" fill-opacity="0.84" text-anchor="end">on gno.land</text>`)

	// Recessed glass nameplate for the holder.
	b.WriteString(`<rect x="86" y="227" width="228" height="32" rx="16" fill="#020b09" fill-opacity="0.90"/>` +
		`<rect x="86.5" y="227.5" width="227" height="31" rx="15.5" fill="none" stroke="url(#vrim)" stroke-width="1.2"/>` +
		`<text x="200" y="248" font-size="17" font-weight="600" fill="#f3fffb" text-anchor="middle">` + xmlText(name) + `</text>`)

	// Backlit 3D glass-tube 100-day track, filled up to the claim day.
	filled := 0
	switch {
	case claimDay >= 100:
		filled = trackWidth
	case claimDay > 0:
		filled = trackWidth * claimDay / 100
	}
	b.WriteString(`<rect x="46" y="280" width="308" height="12" rx="6" fill="#010706" stroke="#ffffff" stroke-opacity="0.09" stroke-width="1"/>` +
		`<rect x="48" y="282" width="304" height="8" rx="4" fill="#ffffff" fill-opacity="0.08"/>`)
	if filled > 0 {
		b.WriteString(`<rect x="48" y="282" width="` + strconv.Itoa(filled) + `" height="8" rx="4" fill="url(#ink)"/>`)
		if filled > 4 {
			b.WriteString(`<rect x="50" y="283" width="` + strconv.Itoa(filled-4) + `" height="2.2" rx="1.1" fill="#ffffff" fill-opacity="0.65"/>`)
		}
	}
	b.WriteString(`<circle cx="352" cy="286" r="5" fill="#03100c" stroke="#b9a8ff" stroke-width="1.8"/>`)
	when := "Claimed before launch"
	if claimDay >= 0 {
		cx := trackLeft + filled
		cxs := strconv.Itoa(cx)
		b.WriteString(`<circle cx="` + cxs + `" cy="286" r="12" fill="#6cf0c8" fill-opacity="0.24" filter="url(#glS)"/>` +
			`<circle cx="` + cxs + `" cy="286" r="7.5" fill="url(#orb)" stroke="#e6fff7" stroke-opacity="0.7" stroke-width="1"/>` +
			`<circle cx="` + strconv.Itoa(cx-2) + `" cy="283.6" r="2.1" fill="#ffffff" fill-opacity="0.92"/>`)
		when = "Claimed on Day " + strconv.Itoa(claimDay)
	}
	b.WriteString(`<text x="48" y="313" font-size="13" font-weight="500" fill="#f3fffb" fill-opacity="0.80">` + when + `</text>` +
		`<text x="352" y="313" font-size="13" font-weight="700" fill="#b9a8ff" text-anchor="end">Day 100</text>`)

	// Embossed 3D Founding or Day 100 seal.
	if founding {
		b.WriteString(`<rect x="106" y="334" width="188" height="34" rx="17" fill="#000000" fill-opacity="0.58" filter="url(#glS)"/>` +
			`<rect x="106" y="331.5" width="188" height="34" rx="17" fill="#0b4e3e"/>` +
			`<rect x="106" y="328" width="188" height="34" rx="17" fill="url(#ink)"/>` +
			`<rect x="107.2" y="329.2" width="185.6" height="31.6" rx="15.8" fill="none" stroke="#ffffff" stroke-opacity="0.62" stroke-width="1.1"/>` +
			`<path d="M126 340l1.4 3.6 3.6 1.4-3.6 1.4-1.4 3.6-1.4-3.6-3.6-1.4 3.6-1.4zM274 340l1.4 3.6 3.6 1.4-3.6 1.4-1.4 3.6-1.4-3.6-3.6-1.4 3.6-1.4z" fill="#04261c" fill-opacity="0.82"/>` +
			`<text x="200" y="350" font-size="14.5" font-weight="800" fill="#04261c" text-anchor="middle">Founding badge</text>`)
	} else {
		b.WriteString(`<rect x="106" y="331.5" width="188" height="34" rx="17" fill="#010706"/>` +
			`<rect x="106" y="328" width="188" height="34" rx="17" fill="#0a1e19" stroke="#ffffff" stroke-opacity="0.28" stroke-width="1.2"/>` +
			`<text x="200" y="350" font-size="14.5" font-weight="700" fill="#f3fffb" fill-opacity="0.88" text-anchor="middle">Day 100 badge</text>`)
	}

	b.WriteString(`<rect x="11" y="7" width="378" height="376" rx="33" fill="none" stroke="url(#bevel)" stroke-width="2"/></g></svg>`)
	return b.String()
}

// xmlText escapes text for an SVG text element, so a name can't add
// markup to the drawing.
func xmlText(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "'", "&apos;")
	return s
}
