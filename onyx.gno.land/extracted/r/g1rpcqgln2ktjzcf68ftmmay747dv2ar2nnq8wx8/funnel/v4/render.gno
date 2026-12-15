package funnel

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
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
	default:
		return "# 404\n\n[Back to Funnel](" + homeLink() + ")\n"
	}
}

// homeLink is the gnoweb path of this realm, e.g. /r/<addr>/funnel/v4.
func homeLink() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Funnel\n\n")
	b.WriteString("**One token in, one GnoSwap position out.**\n\n")
	b.WriteString("Providing liquidity on GnoSwap from a single token normally takes a swap, two pool approvals and a mint, plus working out ticks and amounts by hand. ")
	b.WriteString("Funnel does it in **one call**: it pulls your token, swaps exactly the share your price range needs, mints the position NFT **to your wallet**, and refunds anything the position does not take. ")
	b.WriteString("**ZapOut** does the reverse: it closes your position and pays it out in the one token you choose. ")
	b.WriteString("Funnel never keeps funds between transactions.\n\n")

	b.WriteString("## Zap in three steps\n\n")
	b.WriteString("1. **Hold the token.** To zap GNOT, wrap it first: [wugnot.Deposit](" +
		txlink.Realm("gno.land/r/gnoland/wugnot").NewLink("Deposit").SetSend("1000000ugnot").URL() +
		") (wrapping must be signed by you directly; another realm cannot wrap for you).\n")
	b.WriteString("2. **Approve Funnel once** for that token: [wugnot.Approve](" +
		txlink.Realm("gno.land/r/gnoland/wugnot").NewLink("Approve").AddArgs("spender", selfAddr.String(), "amount", "1000000000000").URL() +
		") or [GNS.Approve](" +
		txlink.Realm("gno.land/r/gnoswap/gns").NewLink("Approve").AddArgs("spender", selfAddr.String(), "amount", "1000000000000").URL() +
		"). Funnel's address: `" + selfAddr.String() + "`\n")
	b.WriteString("3. **Get a quote and zap.** The quote below reads the pool now and fills the ZapIn form for you.\n\n")

	b.WriteString("## Get a quote\n\n")
	b.WriteString(quoteForm(wugnotKey, gnsKey, "1000000", "3000", "1000"))
	b.WriteString("\nAmounts are in base units (1 GNOT = 1,000,000 ugnot). Range is a price band in basis points: 1000 = ±10%, 0 = full range.\n\n")
	b.WriteString("Try: [1 wugnot into wugnot/GNS 0.3%, ±10%](" + quoteURL(wugnotKey, gnsKey, 1_000_000, 3000, 1000) + ") · ")
	b.WriteString("[1 GNS into wugnot/GNS 0.3%, full range](" + quoteURL(gnsKey, wugnotKey, 1_000_000, 3000, 0) + ")\n\n")

	b.WriteString("## Zap out\n\n")
	b.WriteString("Close a position you own and get a single token back. Enter the position ID (the GNFT token ID) and the token you want; the exit page reads the position and fills the ZapOut form.\n\n")
	b.WriteString(exitForm("", wugnotKey))
	b.WriteString("\n")

	b.WriteString("## Activity\n\n")
	b.WriteString(ufmt.Sprintf("| Zaps in | Zaps out | Unique wallets | Pools used |\n| --- | --- | --- | --- |\n| %d | %d | %d | %d |\n\n", totalZaps, totalExits, users.Size(), pools.Size()))
	if len(recent) == 0 {
		b.WriteString("_No zaps yet._\n\n")
	} else {
		b.WriteString("| Height | Wallet | Action | Pool | Position | Details |\n| --- | --- | --- | --- | --- | --- |\n")
		for i := len(recent) - 1; i >= 0; i-- {
			r := recent[i]
			b.WriteString(ufmt.Sprintf("| %d | `%s` | %s | %s | #%d | %s |\n",
				r.Height, short(r.User.String()), actionLabel(r.Kind), shortPool(r.PoolPath), r.PositionID, recordDetails(r)))
		}
		b.WriteString("\n")
	}

	b.WriteString("## How the math works\n\n")
	b.WriteString("- **Range:** a band of ±r around the current price becomes ticks with `1.0001^d ≥ 1+r` (upper) and `1.0001^d ≥ 1/(1−r)` (lower), found by binary search on GnoSwap's own tick math, then widened to the pool's tick spacing.\n")
	b.WriteString("- **Swap share:** with the range's token values v0 (token0 side, priced in token1) and v1, and fee f, Funnel swaps `s = X·v1 / (v1 + v0·(1−f))` of a token0 input, or `s = Y·v0 / (v0 + v1·(1−f))` of a token1 input. All integer Q64.96 math.\n")
	b.WriteString("- **Exit:** ZapOut prices the position's principal with GnoSwap's `GetAmountsForLiquidity`, removes all liquidity (uncollected fees included), returns the NFT in the same call and sells the other side with the same price guard.\n")
	b.WriteString("- **Protection:** ZapIn and ZapOut take the tick you were quoted. It reverts if the pool moved more than your slippage (1 tick = 1 bp), and the swap's minimum output is the quote at that tick minus your slippage.\n\n")
	b.WriteString("Source: this realm and [`zapmath`](/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v2). Funnel is an independent project, not affiliated with Gno.land or GnoSwap.\n")
	return b.String()
}

func renderQuote(query string) (out string) {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Quote\n\nCould not read the query: " + err.Error() + "\n"
	}
	in := values.Get("in")
	other := values.Get("other")
	amountStr := values.Get("amount")
	feeStr := values.Get("fee")
	rangeStr := values.Get("range")
	if rangeStr == "" {
		rangeStr = "0"
	}

	var b strings.Builder
	b.WriteString("# Funnel quote\n\n")

	amount, err1 := strconv.ParseInt(amountStr, 10, 64)
	fee, err2 := strconv.ParseUint(feeStr, 10, 32)
	rangeBps, err3 := strconv.ParseInt(rangeStr, 10, 64)
	if in == "" || other == "" || err1 != nil || err2 != nil || err3 != nil {
		b.WriteString("Fill in every field.\n\n")
		b.WriteString(quoteForm(in, other, amountStr, feeStr, rangeStr))
		return b.String()
	}

	defer func() {
		if r := recover(); r != nil {
			out = b.String() + ufmt.Sprintf("**This zap cannot be planned:** %v\n\n", r) + quoteForm(in, other, amountStr, feeStr, rangeStr)
		}
	}()

	plan := MakePlan(in, amount, other, uint32(fee), rangeBps)

	outToken := other
	b.WriteString(ufmt.Sprintf("Zap **%s** into **%s** (fee tier %s).\n\n", amountLabel(in, amount), shortPool(plan.PoolPath), feeLabel(plan.Fee)))
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Pool tick now | %d |\n", plan.CurrentTick))
	b.WriteString(ufmt.Sprintf("| Position ticks | %d → %d |\n", plan.TickLower, plan.TickUpper))
	if rangeBps == 0 {
		b.WriteString("| Range | full range |\n")
	} else {
		b.WriteString(ufmt.Sprintf("| Range | ±%s |\n", bpsLabel(rangeBps)))
	}
	b.WriteString(ufmt.Sprintf("| Swap first | %s → about %s |\n", amountLabel(in, plan.SwapAmount), amountLabel(outToken, plan.QuotedOut)))
	b.WriteString(ufmt.Sprintf("| Kept as is | %s |\n", amountLabel(in, amount-plan.SwapAmount)))
	b.WriteString(ufmt.Sprintf("| Fees counted | %s (pool + router) |\n", pipsLabel(plan.FeePips)))
	b.WriteString("\nThe swap quote ignores price impact; Funnel refunds whatever the position does not take.\n\n")

	b.WriteString("## Zap now\n\n")
	b.WriteString("Requires an approval of Funnel for " + symbol(in) + " (see the [home page](" + homeLink() + ")). The form is filled with this quote; `refTick` is the tick above.\n\n")
	b.WriteString("<gno-form exec=\"ZapIn\">\n")
	b.WriteString(input("tokenIn", in, "Token you put in"))
	b.WriteString(input("amountIn", strconv.FormatInt(amount, 10), "Amount in base units"))
	b.WriteString(input("tokenOther", other, "Other token of the pool"))
	b.WriteString(input("fee", strconv.FormatUint(uint64(plan.Fee), 10), "Fee tier in pips"))
	b.WriteString(input("rangeBps", strconv.FormatInt(rangeBps, 10), "Range in bps (0 = full)"))
	b.WriteString(input("refTick", strconv.Itoa(int(plan.CurrentTick)), "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("With gnokey:\n\n```\ngnokey maketx call -pkgpath " + pkgPathOf() + " -func ZapIn \\\n")
	b.WriteString(ufmt.Sprintf("  -args %s -args %d -args %s -args %d -args %d -args %d -args 100 -args 0 \\\n", in, amount, other, plan.Fee, rangeBps, plan.CurrentTick))
	b.WriteString(gasLine)
	b.WriteString("[Back to Funnel](" + homeLink() + ")\n")
	return b.String()
}

// gasLine ends the gnokey snippets. A zap uses about 250M-350M gas.
const gasLine = "  -gas-fee 500000ugnot -gas-wanted 450000000 -broadcast -chainid <chain> -remote <rpc> <key>\n```\n\n"

func renderExit(query string) (out string) {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Exit\n\nCould not read the query: " + err.Error() + "\n"
	}
	idStr := values.Get("id")
	tokenOut := values.Get("out")

	var b strings.Builder
	b.WriteString("# Funnel exit\n\n")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil || tokenOut == "" {
		b.WriteString("Fill in the position ID and the token you want back.\n\n")
		b.WriteString(exitForm(idStr, tokenOut))
		return b.String()
	}

	defer func() {
		if r := recover(); r != nil {
			out = b.String() + ufmt.Sprintf("**This exit cannot be planned:** %v\n\n", r) + exitForm(idStr, tokenOut)
		}
	}()

	plan := MakeExitPlan(id, tokenOut)

	b.WriteString(ufmt.Sprintf("Close position **#%d** in **%s** and receive **%s**.\n\n", id, shortPool(plan.PoolPath), symbol(tokenOut)))
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Owner | `%s` |\n", plan.Owner.String()))
	if plan.Approved {
		b.WriteString("| Funnel approved for this NFT | yes |\n")
	} else {
		b.WriteString("| Funnel approved for this NFT | **not yet**: step 1 below |\n")
	}
	b.WriteString(ufmt.Sprintf("| Position ticks | %d → %d |\n", plan.TickLower, plan.TickUpper))
	b.WriteString(ufmt.Sprintf("| Pool tick now | %d |\n", plan.CurrentTick))
	b.WriteString(ufmt.Sprintf("| Principal now | %s + %s |\n", amountLabel(plan.Token0, plan.Amount0), amountLabel(plan.Token1, plan.Amount1)))
	b.WriteString(ufmt.Sprintf("| Sell | %s → about %s |\n", amountLabel(plan.SellToken, plan.SellAmount), amountLabel(tokenOut, plan.QuotedOut)))
	b.WriteString(ufmt.Sprintf("| Estimated payout | **%s** |\n", amountLabel(tokenOut, plan.EstimateOut)))
	b.WriteString(ufmt.Sprintf("| Fees counted | %s (pool + router) |\n", pipsLabel(plan.FeePips)))
	b.WriteString("\nUncollected swap fees are paid out too (net of GnoSwap's withdrawal fee) and are not in the estimate. The empty position NFT comes back to you in the same transaction.\n\n")

	b.WriteString("## Zap out now\n\n")
	b.WriteString("1. **Approve Funnel for this NFT:** [gnft.Approve(" + short(selfAddr.String()) + ", " + idStr + ")](" +
		txlink.Realm("gno.land/r/gnoswap/gnft").NewLink("Approve").AddArgs("approved", selfAddr.String(), "tid", idStr).URL() + ")\n")
	b.WriteString("2. **Sign ZapOut.** The form is filled with this plan; `refTick` is the tick above. Only the owner can zap a position out.\n\n")
	b.WriteString("<gno-form exec=\"ZapOut\">\n")
	b.WriteString(input("positionId", idStr, "Position ID"))
	b.WriteString(input("tokenOut", tokenOut, "Token you receive"))
	b.WriteString(input("refTick", strconv.Itoa(int(plan.CurrentTick)), "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("With gnokey:\n\n```\ngnokey maketx call -pkgpath gno.land/r/gnoswap/gnft -func Approve \\\n")
	b.WriteString(ufmt.Sprintf("  -args %s -args %d \\\n", selfAddr.String(), id))
	b.WriteString("  -gas-fee 100000ugnot -gas-wanted 50000000 -broadcast -chainid <chain> -remote <rpc> <key>\n")
	b.WriteString("gnokey maketx call -pkgpath " + pkgPathOf() + " -func ZapOut \\\n")
	b.WriteString(ufmt.Sprintf("  -args %d -args %s -args %d -args 100 -args 0 \\\n", id, tokenOut, plan.CurrentTick))
	b.WriteString(gasLine)
	b.WriteString("[Back to Funnel](" + homeLink() + ")\n")
	return b.String()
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
	if kind == "out" {
		return "zap out"
	}
	return "zap in"
}

func recordDetails(r ZapRecord) string {
	t0, t1 := r.PoolPath, r.PoolPath
	if parts := strings.Split(r.PoolPath, ":"); len(parts) == 3 {
		t0, t1 = parts[0], parts[1]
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
