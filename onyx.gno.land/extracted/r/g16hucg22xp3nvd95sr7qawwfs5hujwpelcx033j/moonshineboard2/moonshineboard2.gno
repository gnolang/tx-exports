// Moonshine board (display realm, Onyx testnet).
//
// Read-only markdown view over the Moonshine bonding-curve launcher
// (gno.land/r/g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma/launcher).
// This realm holds no funds and no tokens of its own: every number
// below is read live from the launcher through its exported getters
// (ListTokens, GetToken, Price, CurveState, GraduationEscrow).
//
// Token names, symbols, and descriptions are free-form text supplied
// by token creators. They are escaped into table cells here (see
// escCell) so a crafted name cannot break the table or inject
// markdown structure.
package moonshineboard2

import (
	"strconv"
	"strings"

	"gno.land/r/g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma/launcher"
)

// Render prints Moonshine state as markdown.
//   ""             every token + how it works
//   "token/<id>"   one token in detail (use the full ID from the Tokens table, not the symbol)
//   "help"         this list
func Render(path string) string {
	if path == "" {
		return renderSummary()
	}
	if path == "help" {
		return "# Moonshine\n\nPaths:\n  (empty) every token\n  token/<id> one token in detail\n  help this list\n"
	}
	if strings.HasPrefix(path, "token/") {
		return renderToken(path[len("token/"):])
	}
	return "# Moonshine\n\nUnknown path. Try `help`.\n"
}

func renderSummary() string {
	out := "# Moonshine\n\n"
	out += "Home brewed tokens on a bonding curve. Buy early, graduate to GnoSwap.\n\n"
	out += "## How it works\n\n"
	out += "- Create a token with a name, symbol, description, and image.\n"
	out += "- Buy on the curve with WUGNOT (approve this realm to spend your WUGNOT first). 1% goes to the creator and 1% to the protocol, taken off the top before the curve sees the money.\n"
	out += "- Sell back to the curve any time before graduation: tokens are burned and WUGNOT is paid out.\n"
	out += "- A token graduates once its reserve reaches 85,000 uWUGNOT. The pool reserve (200,000,000 tokens) is then minted to the factory and held, with the collected WUGNOT, as escrow for the GnoSwap pool.\n\n"
	ids := launcher.ListTokens()
	if len(ids) == 0 {
		out += "No tokens yet.\n"
		return out
	}
	out += "## Tokens\n\n"
	out += "| Token | ID | Name | Sold | Reserve (WUGNOT) | Price (WUGNOT) | Status |\n| --- | --- | --- | --- | --- | --- | --- |\n"
	graduated := false
	for _, id := range ids {
		info := launcher.GetToken(id)
		status := "live"
		if info.Graduated {
			status = "graduated"
			graduated = true
		}
		out += "| " + escCell(info.Symbol) + " | " + escCell(info.ID) + " | " + escCell(info.Name) + " | " + fmtDec(info.Sold, 1_000_000) + " | " + fmtDec(info.Reserve, 1_000_000) + " | " + fmtDec(launcher.Price(id), 1_000_000_000) + " | " + status + " |\n"
	}
	out += "\nOpen token/<id> with the ID from the table for one token in detail.\n"
	if graduated {
		out += "\n## Graduated escrow\n\n"
		out += "| Token | Escrow tokens | Escrow WUGNOT |\n| --- | --- | --- |\n"
		for _, id := range ids {
			info := launcher.GetToken(id)
			if !info.Graduated {
				continue
			}
			tok, wug := launcher.GraduationEscrow(id)
			out += "| " + escCell(info.Symbol) + " | " + fmtDec(tok, 1_000_000) + " | " + fmtDec(wug, 1_000_000) + " |\n"
		}
	}
	out += "\n## Trade\n\n"
	out += "Trade tokens at https://moonshineland.vercel.app\n"
	return out
}

func renderToken(id string) string {
	found := false
	for _, tid := range launcher.ListTokens() {
		if tid == id {
			found = true
			break
		}
	}
	if !found {
		return "# Moonshine\n\nUnknown token: " + escCell(id) + "\n"
	}
	info := launcher.GetToken(id)
	out := "# Moonshine\n\n"
	out += "## Token " + escCell(info.Symbol) + "\n\n"
	out += "| Field | Value |\n| --- | --- |\n"
	out += "| ID | " + escCell(info.ID) + " |\n"
	out += "| Name | " + escCell(info.Name) + " |\n"
	out += "| Symbol | " + escCell(info.Symbol) + " |\n"
	out += "| Creator | " + info.Creator.String() + " |\n"
	out += "| Description | " + escCell(info.Description) + " |\n"
	out += "| Sold | " + fmtDec(info.Sold, 1_000_000) + " |\n"
	out += "| Reserve | " + fmtDec(info.Reserve, 1_000_000) + " WUGNOT |\n"
	out += "| Price | " + fmtDec(launcher.Price(id), 1_000_000_000) + " WUGNOT |\n"
	out += "| Protocol fees | " + fmtDec(info.ProtocolFees, 1_000_000) + " WUGNOT |\n"
	out += "| Total supply | " + fmtDec(info.TotalSupply, 1_000_000) + " |\n"
	status := "live"
	if info.Graduated {
		status = "graduated"
	}
	out += "| Status | " + status + " |\n"
	if info.Graduated {
		tok, wug := launcher.GraduationEscrow(id)
		out += "| Escrow tokens | " + fmtDec(tok, 1_000_000) + " |\n"
		out += "| Escrow WUGNOT | " + fmtDec(wug, 1_000_000) + " |\n"
	}
	if info.Image != "" {
		out += "\nImage: " + escCell(info.Image) + "\n"
	}
	return out
}

// fmtDec prints v/scale as a decimal with up to the scale's digits,
// trimming trailing zeros: fmtDec(37524503, 1e9) -> "0.037524503",
// fmtDec(101000000, 1e6) -> "101".
func fmtDec(v int64, scale int64) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	whole := v / scale
	frac := v % scale
	sign := ""
	if neg {
		sign = "-"
	}
	if frac == 0 {
		return sign + strconv.FormatInt(whole, 10)
	}
	digits := len(strconv.FormatInt(scale-1, 10))
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < digits {
		fs = "0" + fs
	}
	for len(fs) > 0 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return sign + strconv.FormatInt(whole, 10) + "." + fs
}

// escCell neutralizes the bytes that would let user-supplied text
// break out of a markdown table cell: backslash first, then pipe,
// brackets, backtick, and line breaks.
func escCell(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	s = strings.ReplaceAll(s, "`", "\\`")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}
