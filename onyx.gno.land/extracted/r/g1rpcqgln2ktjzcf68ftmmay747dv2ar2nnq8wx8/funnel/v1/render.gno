package funnel

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"
	gnsKey    = "gno.land/r/gnoswap/gns.GNS"
)

// Render serves the home page and the quote page:
//
//	""                       overview, how to zap, stats, recent zaps
//	"quote?in=&other=&amount=&fee=&range="  a live plan with a prefilled ZapIn form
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
	default:
		return "# 404\n\n[Back to Funnel](" + homeLink() + ")\n"
	}
}

// homeLink is the gnoweb path of this realm, e.g. /r/<addr>/funnel/v1.
func homeLink() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Funnel\n\n")
	b.WriteString("**One token in, one GnoSwap position out.**\n\n")
	b.WriteString("Providing liquidity on GnoSwap from a single token normally takes a swap, two pool approvals and a mint, plus working out ticks and amounts by hand. ")
	b.WriteString("Funnel does it in **one call**: it pulls your token, swaps exactly the share your price range needs, mints the position NFT **to your wallet**, and refunds anything the position does not take. ")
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

	b.WriteString("## Activity\n\n")
	b.WriteString(ufmt.Sprintf("| Zaps | Unique wallets | Pools used |\n| --- | --- | --- |\n| %d | %d | %d |\n\n", totalZaps, users.Size(), pools.Size()))
	if len(recent) == 0 {
		b.WriteString("_No zaps yet._\n\n")
	} else {
		b.WriteString("| Height | Wallet | Pool | In | Swapped | Position | Ticks | Refund0 / Refund1 |\n| --- | --- | --- | --- | --- | --- | --- | --- |\n")
		for i := len(recent) - 1; i >= 0; i-- {
			r := recent[i]
			b.WriteString(ufmt.Sprintf("| %d | `%s` | %s | %d %s | %d | #%d | %d → %d | %d / %d |\n",
				r.Height, short(r.User.String()), shortPool(r.PoolPath), r.AmountIn, symbol(r.TokenIn),
				r.Swapped, r.PositionID, r.TickLower, r.TickUpper, r.Refund0, r.Refund1))
		}
		b.WriteString("\n")
	}

	b.WriteString("## How the math works\n\n")
	b.WriteString("- **Range:** a band of ±r around the current price becomes ticks with `1.0001^d ≥ 1+r` (upper) and `1.0001^d ≥ 1/(1−r)` (lower), found by binary search on GnoSwap's own tick math, then widened to the pool's tick spacing.\n")
	b.WriteString("- **Swap share:** with the range's token values v0 (token0 side, priced in token1) and v1, and fee f, Funnel swaps `s = X·v1 / (v1 + v0·(1−f))` of a token0 input, or `s = Y·v0 / (v0 + v1·(1−f))` of a token1 input. All integer Q64.96 math.\n")
	b.WriteString("- **Protection:** ZapIn takes the tick you were quoted. It reverts if the pool moved more than your slippage (1 tick = 1 bp), and the swap's minimum output is the quote at that tick minus your slippage.\n\n")
	b.WriteString("Source: this realm and [`zapmath`](/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v1). Funnel is an independent project, not affiliated with Gno.land or GnoSwap.\n")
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
	b.WriteString(ufmt.Sprintf("Zap **%d %s** into **%s** (fee tier %s).\n\n", amount, symbol(in), shortPool(plan.PoolPath), feeLabel(plan.Fee)))
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString(ufmt.Sprintf("| Pool tick now | %d |\n", plan.CurrentTick))
	b.WriteString(ufmt.Sprintf("| Position ticks | %d → %d |\n", plan.TickLower, plan.TickUpper))
	if rangeBps == 0 {
		b.WriteString("| Range | full range |\n")
	} else {
		b.WriteString(ufmt.Sprintf("| Range | ±%s |\n", bpsLabel(rangeBps)))
	}
	b.WriteString(ufmt.Sprintf("| Swap first | %d %s → about %d %s |\n", plan.SwapAmount, symbol(in), plan.QuotedOut, symbol(outToken)))
	b.WriteString(ufmt.Sprintf("| Kept as is | %d %s |\n", amount-plan.SwapAmount, symbol(in)))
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
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 200000000 -broadcast -chainid <chain> -remote <rpc> <key>\n```\n\n")
	b.WriteString("[Back to Funnel](" + homeLink() + ")\n")
	return b.String()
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
