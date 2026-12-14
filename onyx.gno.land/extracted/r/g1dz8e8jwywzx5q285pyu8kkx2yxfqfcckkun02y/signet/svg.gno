package signet

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// RenderKeyRingSVG builds a crisp, zero-dependency pure-Gno SVG diagram illustrating
// a Signet Smart Account's isolated cur.Sub() vault, active hardware Passkeys,
// spending cap meter, and DKIM recovery guardian shield.
func RenderKeyRingSVG(acct *Account, balanceUgnot int64) string {
	var sb strings.Builder
	sb.Grow(2048)

	active := countActiveKeys(acct)
	revoked := len(acct.Keys) - active
	var zeroHash [32]byte
	hasGuardian := acct.Recovery.GuardianHash != zeroHash

	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 260" width="720" height="260">`)
	sb.WriteString(`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#0b1020"/><stop offset="100%" stop-color="#131c31"/></linearGradient></defs>`)
	sb.WriteString(`<rect width="720" height="260" rx="16" fill="url(#bg)" stroke="#253456" stroke-width="1.5"/>`)

	// Header strip
	sb.WriteString(`<text x="24" y="34" fill="#94a3b8" font-family="monospace" font-size="11" letter-spacing="1.5">SIGNET SMART ACCOUNT // GNO v1.8.1 cur.Sub() VAULT</text>`)
	sb.WriteString(`<text x="24" y="60" fill="#f8fafc" font-family="system-ui,sans-serif" font-size="22" font-weight="700">`)
	sb.WriteString(svgEscape(acct.ID))
	sb.WriteString(`</text>`)

	// Balance pill
	sb.WriteString(`<rect x="520" y="20" width="176" height="46" rx="10" fill="#0f172a" stroke="#10b981" stroke-width="1.2"/>`)
	sb.WriteString(`<text x="534" y="37" fill="#6ee7b7" font-family="monospace" font-size="10">NATIVE BALANCE</text>`)
	sb.WriteString(`<text x="534" y="56" fill="#ecfdf5" font-family="monospace" font-size="14" font-weight="700">`)
	sb.WriteString(formatGNOT(balanceUgnot))
	sb.WriteString(`</text>`)

	// Isolated cur.Sub address
	sb.WriteString(`<text x="24" y="82" fill="#38bdf8" font-family="monospace" font-size="11">`)
	sb.WriteString(acct.Address.String())
	sb.WriteString(`</text>`)

	// Center vault hub
	sb.WriteString(`<circle cx="150" cy="170" r="46" fill="#0f172a" stroke="#38bdf8" stroke-width="2"/>`)
	sb.WriteString(`<text x="150" y="164" text-anchor="middle" fill="#f8fafc" font-family="monospace" font-size="13" font-weight="700">`)
	sb.WriteString(strconv.Itoa(acct.Policy.Threshold) + "-of-" + strconv.Itoa(active))
	sb.WriteString(`</text>`)
	sb.WriteString(`<text x="150" y="182" text-anchor="middle" fill="#94a3b8" font-family="monospace" font-size="10">P-256 RING</text>`)

	// Passkey nodes (up to 4 displayed cleanly)
	maxShow := len(acct.Keys)
	if maxShow > 4 {
		maxShow = 4
	}
	for i := 0; i < maxShow; i++ {
		k := acct.Keys[i]
		y := 104 + i*36
		stroke := "#10b981"
		badge := "ACTIVE"
		if k.Revoked {
			stroke = "#ef4444"
			badge = "REVOKED"
		}
		sb.WriteString(`<line x1="196" y1="170" x2="256" y2="` + strconv.Itoa(y+14) + `" stroke="` + stroke + `" stroke-width="1.5" stroke-dasharray="4 3"/>`)
		sb.WriteString(`<rect x="256" y="` + strconv.Itoa(y) + `" width="234" height="28" rx="7" fill="#0f172a" stroke="` + stroke + `" stroke-width="1.2"/>`)
		sb.WriteString(`<text x="268" y="` + strconv.Itoa(y+18) + `" fill="#e2e8f0" font-family="monospace" font-size="11">`)
		sb.WriteString(svgEscape(k.KeyID + " " + truncateStr(k.Label, 15)))
		sb.WriteString(`</text>`)
		sb.WriteString(`<text x="480" y="` + strconv.Itoa(y+18) + `" text-anchor="end" fill="` + stroke + `" font-family="monospace" font-size="10">` + badge + `</text>`)
	}

	// Right column: Policy & DKIM Shield
	sb.WriteString(`<rect x="520" y="96" width="176" height="66" rx="10" fill="#0f172a" stroke="#334155" stroke-width="1.2"/>`)
	sb.WriteString(`<text x="534" y="115" fill="#94a3b8" font-family="monospace" font-size="10">SPENDING POLICY</text>`)
	sb.WriteString(`<text x="534" y="134" fill="#f8fafc" font-family="monospace" font-size="11">Tx Cap: `)
	if acct.Policy.PerTxCapUgnot > 0 {
		sb.WriteString(formatGNOT(acct.Policy.PerTxCapUgnot))
	} else {
		sb.WriteString("None")
	}
	sb.WriteString(`</text>`)
	sb.WriteString(`<text x="534" y="151" fill="#cbd5e1" font-family="monospace" font-size="10">Nonce: ` + strconv.FormatUint(acct.Nonce, 10) + ` | Revoked: ` + strconv.Itoa(revoked) + `</text>`)

	// DKIM Guardian card
	dkimColor := "#64748b"
	dkimStatus := "UNCONFIGURED"
	if acct.Recovery.Pending {
		dkimColor = "#f59e0b"
		dkimStatus = "TIMELOCK ACTIVE"
	} else if hasGuardian {
		dkimColor = "#818cf8"
		dkimStatus = "GUARDIAN ARMED"
	}
	sb.WriteString(`<rect x="520" y="176" width="176" height="64" rx="10" fill="#0f172a" stroke="` + dkimColor + `" stroke-width="1.2"/>`)
	sb.WriteString(`<text x="534" y="195" fill="#94a3b8" font-family="monospace" font-size="10">DKIM EMAIL RECOVERY</text>`)
	sb.WriteString(`<text x="534" y="214" fill="` + dkimColor + `" font-family="monospace" font-size="12" font-weight="700">` + dkimStatus + `</text>`)
	sb.WriteString(`<text x="534" y="231" fill="#cbd5e1" font-family="monospace" font-size="10">Timelock: ` + strconv.FormatInt(acct.Recovery.TimelockBlocks, 10) + ` blks</text>`)

	sb.WriteString(`</svg>`)
	return sb.String()
}

// RenderKeyRingSVGDataURI encodes the SVG into a data URI image safe for gnoweb Markdown.
func RenderKeyRingSVGDataURI(acct *Account, balanceUgnot int64) string {
	svg := RenderKeyRingSVG(acct, balanceUgnot)
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

func svgEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return s
}

func truncateStr(s string, max int) string {
	if len(s) <= max {
		return s
	}
	return s[:max-1] + "."
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac < 0 {
		frac = -frac
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	// Show 3 decimal places cleanly
	return strconv.FormatInt(whole, 10) + "." + fracStr[:3] + " GNOT"
}
