package funnel

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"
	gnsKey    = "gno.land/r/gnoswap/gns.GNS"
)

// Render serves the home page, the quote page and the exit page:
//
//	""                                      overview, how to zap, stats, recent zaps
//	"quote?in=&other=&amount=&fee=&range="  a live plan with a prefilled ZapIn form
//	"exit?id=&out="                         a live exit plan with a prefilled ZapOut form
//	"rebalance?id=&range="                  a live rebalance plan with a prefilled Rebalance form
//	"wallet?addr="                          the positions Funnel minted for a wallet, with actions
//	"compound?id="                          a position with prefilled Compound and AddTo forms
//	"blocks?amount=&range=&weights="         read-only wugnot budget and route estimate
//	"pools"                                 every GnoSwap pool, live, with a zap button
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch route {
	case "":
		return renderHome()
	case "quote":
		return renderQuote(query)
	case "exit":
		return renderExit(query)
	case "rebalance":
		return renderRebalance(query)
	case "wallet":
		return renderWallet(query)
	case "compound":
		return renderCompound(query)
	case "strategies":
		return renderStrategies(query)
	case "strategy":
		return renderStrategy(query)
	case "blocks":
		return renderBlocks(query)
	case "pools":
		return renderPools()
	default:
		return "# 404\n\n" + button(homeLink(), "Back to Funnel", "outline") + "\n"
	}
}

// homeLink is the gnoweb path of this realm, e.g. /r/<addr>/funnel/v8.
func homeLink() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}

func exitForm(id, tokenOut string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"exit\">\n")
	b.WriteString(input("id", id, "Position ID, e.g. 43"))
	b.WriteString(input("out", tokenOut, "Token you want back (registry key)"))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func actionLabel(kind string) string {
	switch kind {
	case "blocks":
		return "block strategy"
	case "many":
		return "batch exit"
	case "dust":
		return "fees returned"
	case "out":
		return "zap out"
	case "rebalance":
		return "rebalance"
	case "compound":
		return "compound"
	case "add":
		return "add to"
	}
	return "zap in"
}

func recordDetails(r ZapRecord) string {
	t0, t1 := r.PoolPath, r.PoolPath
	if parts := strings.Split(r.PoolPath, ":"); len(parts) == 3 {
		t0, t1 = parts[0], parts[1]
	}
	if r.Kind == "rebalance" {
		return ufmt.Sprintf("from #%d, sold %s, new ticks %d → %d, refund %s / %s",
			r.FromID, amountLabel(r.TokenIn, r.Swapped), r.TickLower, r.TickUpper,
			amountLabel(t0, r.Refund0), amountLabel(t1, r.Refund1))
	}
	if r.Kind == "compound" || r.Kind == "add" {
		s := ufmt.Sprintf("#%d: fees %s / %s", r.PositionID, amountLabel(t0, r.Fees0), amountLabel(t1, r.Fees1))
		if r.Kind == "add" {
			s += " + " + amountLabel(r.TokenIn, r.AmountIn)
		}
		return s + ufmt.Sprintf(" added, refund %s / %s", amountLabel(t0, r.Refund0), amountLabel(t1, r.Refund1))
	}
	if r.Kind == "out" {
		s := amountLabel(r.TokenIn, r.AmountIn) + " paid out"
		if r.Refund0 > 0 {
			s += ufmt.Sprintf(" (+%d of the other token, too small to sell)", r.Refund0)
		}
		return s
	}
	return ufmt.Sprintf("%s in, ticks %d → %d, refund %s / %s",
		amountLabel(r.TokenIn, r.AmountIn), r.TickLower, r.TickUpper,
		amountLabel(t0, r.Refund0), amountLabel(t1, r.Refund1))
}

// amountLabel shows base units with the token's decimals, e.g. "1.5 wugnot".
func amountLabel(tokenKey string, amount int64) string {
	decimals := 0
	if tokenKey == wugnotKey {
		decimals = 6 // 1 wugnot base unit is 1 ugnot; the token itself reports 0
	} else if tok := grc20reg.Get(tokenKey); tok != nil {
		decimals = tok.GetDecimals()
	}
	return formatDecimal(amount, decimals) + " " + symbol(tokenKey)
}

// formatDecimal writes amount / 10^decimals without trailing zeros.
func formatDecimal(amount int64, decimals int) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	s := strconv.FormatInt(amount, 10)
	if decimals > 0 {
		for len(s) <= decimals {
			s = "0" + s
		}
		whole, frac := s[:len(s)-decimals], strings.TrimRight(s[len(s)-decimals:], "0")
		s = whole
		if frac != "" {
			s += "." + frac
		}
	}
	if neg {
		s = "-" + s
	}
	return s
}

func quoteForm(in, other, amount, fee, rangeBps string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"quote\">\n")
	b.WriteString(input("in", in, "Token you put in (registry key)"))
	b.WriteString(input("other", other, "Other token of the pool"))
	b.WriteString(input("amount", amount, "Amount in base units"))
	b.WriteString(input("fee", fee, "Fee tier in pips: 100, 500, 3000 or 10000"))
	b.WriteString(input("range", rangeBps, "Range in bps, e.g. 1000 = ±10%, 0 = full"))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func input(name, value, placeholder string) string {
	return ufmt.Sprintf("<gno-input name=\"%s\" type=\"text\" value=\"%s\" placeholder=\"%s\" />\n", name, htmlAttr(value), htmlAttr(placeholder))
}

func htmlAttr(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return strings.ReplaceAll(s, ">", "&gt;")
}

func quoteURL(in, other string, amount int64, fee uint32, rangeBps int64) string {
	q := url.Values{}
	q.Set("in", in)
	q.Set("other", other)
	q.Set("amount", strconv.FormatInt(amount, 10))
	q.Set("fee", strconv.FormatUint(uint64(fee), 10))
	q.Set("range", strconv.FormatInt(rangeBps, 10))
	return homeLink() + ":quote?" + q.Encode()
}

func pkgPathOf() string { return selfPath }

func symbol(tokenKey string) string {
	if i := strings.LastIndex(tokenKey, "."); i >= 0 && i+1 < len(tokenKey) {
		return tokenKey[i+1:]
	}
	return tokenKey
}

func shortPool(poolPath string) string {
	parts := strings.Split(poolPath, ":")
	if len(parts) != 3 {
		return poolPath
	}
	fee, err := strconv.ParseUint(parts[2], 10, 32)
	if err != nil {
		return poolPath
	}
	return symbol(parts[0]) + "/" + symbol(parts[1]) + " " + feeLabel(uint32(fee))
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}

func feeLabel(fee uint32) string { return pipsLabel(uint64(fee)) }

// pipsLabel formats pips (1,000,000 = 100%) as a percentage.
func pipsLabel(p uint64) string {
	whole := p / 10_000
	frac := p % 10_000
	s := strconv.FormatUint(whole, 10)
	if frac != 0 {
		f := strconv.FormatUint(frac+10_000, 10)[1:]
		s += "." + strings.TrimRight(f, "0")
	}
	return s + "%"
}

func bpsLabel(bps int64) string { return pipsLabel(uint64(bps) * 100) }

// maxWalletRows bounds how many positions the wallet page evaluates.
const maxWalletRows = 20

func rebalanceForm(id, rangeBps string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"rebalance\">\n")
	b.WriteString(input("id", id, "Position ID, e.g. 44"))
	b.WriteString(input("range", rangeBps, "New band in bps, e.g. 1000 = ±10%, 0 = full"))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func walletForm(addr string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"wallet\">\n")
	b.WriteString(input("addr", addr, "Wallet address, g1..."))
	b.WriteString("</gno-form>\n")
	return b.String()
}

func exitURL(id uint64, tokenOut string) string {
	q := url.Values{}
	q.Set("id", strconv.FormatUint(id, 10))
	q.Set("out", tokenOut)
	return homeLink() + ":exit?" + q.Encode()
}

func compoundURL(id uint64) string {
	return homeLink() + ":compound?id=" + strconv.FormatUint(id, 10)
}

func rebalanceURL(id uint64, rangeBps int64) string {
	q := url.Values{}
	q.Set("id", strconv.FormatUint(id, 10))
	q.Set("range", strconv.FormatInt(rangeBps, 10))
	return homeLink() + ":rebalance?" + q.Encode()
}

// safeReason turns a recovered panic into one line of inline code, so text
// that came from the query string can never render as a link or markup.
func safeReason(r interface{}) string {
	msg := ufmt.Sprintf("%v", r)
	msg = strings.NewReplacer("`", "'", "\n", " ", "\r", " ", "<", "(", ">", ")").Replace(msg)
	if len(msg) > 160 {
		msg = msg[:160] + "..."
	}
	return "`" + msg + "`"
}

// shortKey trims a user-supplied token key before it is echoed in an error.
func shortKey(key string) string {
	if len(key) > 80 {
		return key[:80] + "..."
	}
	return key
}

func compoundForm(id string) string {
	var b strings.Builder
	b.WriteString("<gno-form path=\"compound\">\n")
	b.WriteString(input("id", id, "Position ID, e.g. 50"))
	b.WriteString("</gno-form>\n")
	return b.String()
}
