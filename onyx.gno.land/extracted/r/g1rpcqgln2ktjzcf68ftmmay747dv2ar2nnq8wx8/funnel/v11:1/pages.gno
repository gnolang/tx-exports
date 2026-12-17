package funnel

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"

	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
)

// ---------------------------------------------------------------- home

func renderHome() string {
	var b strings.Builder
	b.WriteString("# " + icon("funnel") + " Funnel\n\n")
	b.WriteString("**One token in, one GnoSwap position out.**\n\n")
	b.WriteString("Providing liquidity on GnoSwap from a single token normally takes a swap, two approvals, a mint and some tick math. ")
	b.WriteString("Funnel does it in **one call**, and the position NFT lands in your wallet. ")
	b.WriteString("Getting out, moving your range or reinvesting fees is one call too. Funnel never keeps funds between transactions.\n\n")
	b.WriteString(button(homeLink()+":pools", "Zap in", "") + " " +
		button(homeLink()+":wallet", "My positions", "outline") + " " +
		button(homeLink()+":blocks", "Plan blocks", "outline") + " " +
		button(homeLink()+":strategies", "Strategies", "outline") + "\n\n")
	b.WriteString(chainBanner())

	actions := totalZaps + totalExits + totalRebalances + totalCompounds + totalDustReturns
	b.WriteString(cards([]string{
		ufmt.Sprintf("**%d actions**\n\nfrom %s", actions, plural(int64(users.Size()), "wallet")),
		ufmt.Sprintf("**%s**\n\nminted to wallets", plural(totalZaps+totalRebalances+extraMints, "position")),
		ufmt.Sprintf("**%s**\n\nused so far", plural(int64(pools.Size()), "pool")),
	}, 3))
	b.WriteString("---\n\n")

	b.WriteString("## " + icon("lightning") + " One call for each step\n\n")
	b.WriteString(cards([]string{
		"**" + icon("arrow-down-circle") + " Zap in**\n\nOne token in. Funnel swaps exactly the share your range needs and mints the position to you.\n\n[Pick a pool →](" + homeLink() + ":pools)",
		"**" + icon("arrow-up-circle") + " Zap out**\n\nClose a position and get everything back in the one token you choose.\n\n[Pick a position →](" + homeLink() + ":wallet)",
	}, 2))
	b.WriteString(cards([]string{
		"**" + icon("target") + " Rebalance**\n\nPrice left your range? Move the position to a new band around today's price, fees included.\n\n[Pick a position →](" + homeLink() + ":wallet)",
		"**" + icon("refresh") + " Compound**\n\nPut earned fees back into the same position, or add one more token to it. Same NFT, more liquidity.\n\n[Pick a position →](" + homeLink() + ":wallet)",
	}, 2))
	b.WriteString("---\n\n")

	b.WriteString("## " + icon("list-numbered") + " Zap in three steps\n\n")
	b.WriteString("1. **Hold the token.** To zap GNOT, wrap it first: [wugnot.Deposit](" +
		txlink.Realm("gno.land/r/gnoland/wugnot").NewLink("Deposit").SetSend("1000000ugnot").URL() +
		"). Wrapping must be signed by you; another realm cannot wrap for you.\n")
	b.WriteString("2. **Pick a pool.** Enter your deposit and review the live quote.\n")
	b.WriteString("3. **Approve the quoted amount** for Funnel at `" + selfAddr.String() + "`, then confirm ZapIn. If the amount changes, get a new quote.\n\n")
	b.WriteString(button(homeLink()+":pools", "Browse pools", "") + "\n\n")
	b.WriteString(details("Quote any pair by hand", quoteForm(wugnotKey, gnsKey, "1000000", "3000", "1000")+
		"\nAmounts are in base units (1 GNOT = 1,000,000 ugnot). Range is a price band in basis points: 1000 = ±10%, 0 = full range.\n"))
	b.WriteString("---\n\n")

	b.WriteString("## " + icon("cube") + " Manage a position\n\n")
	b.WriteString("Enter a wallet to see every position Funnel minted for it, live, with one-click exits, rebalances and compounds.\n\n")
	b.WriteString(walletForm(""))
	b.WriteString("\n")
	b.WriteString(details("Zap out by position ID", exitForm("", wugnotKey)))
	b.WriteString(details("Rebalance by position ID", rebalanceForm("", "1000")))
	b.WriteString(details("Compound by position ID", compoundForm("")))
	b.WriteString("---\n\n")

	b.WriteString("## " + icon("share") + " How it works\n\n")
	b.WriteString("```mermaid\nsequenceDiagram\n  participant U as Your wallet\n  participant F as Funnel\n  participant R as GnoSwap router\n  participant P as GnoSwap position\n")
	b.WriteString("  U->>F: ZapIn(one token)\n  F->>R: swap the right share\n  R-->>F: the other token\n  F->>P: Mint(both tokens)\n  P-->>U: position NFT\n  F-->>U: leftovers refunded\n```\n\n")
	b.WriteString("ZapOut, Rebalance and Compound take the NFT from you only inside the call, with your one-time approval, and hand it back before the call ends. ")
	b.WriteString("Every action takes the price tick you were quoted and reverts if the pool moved more than your slippage.\n\n")
	b.WriteString(details("The math", mathNotes()))
	b.WriteString("---\n\n")

	b.WriteString("## For builders\n\n")
	b.WriteString("Use `MakeBlockPlan` to preview the split, `ZapInBlocks` to mint, `GetStrategy` to read a saved allocation and `ZapOutMany` to exit approved positions from one pool. Each call acts on the immediate caller’s assets.\n\n")
	b.WriteString("## " + icon("timeline") + " Recent activity\n\n")
	if len(recent) == 0 {
		b.WriteString("_No zaps yet._\n\n")
	} else {
		b.WriteString("| Action | Position | Pool | Result | Wallet | Height |\n| --- | --- | --- | --- | --- | --- |\n")
		for i := len(recent) - 1; i >= 0; i-- {
			r := recent[i]
			pos := "#" + strconv.FormatUint(r.PositionID, 10)
			if r.Kind == "blocks" {
				pos = "[Strategy " + strconv.FormatUint(r.FromID, 10) + "](" + strategyURL(r.FromID) + ")"
			}
			if r.Kind == "many" {
				pos = "Multiple NFTs"
			}
			if r.Kind == "rebalance" {
				pos = ufmt.Sprintf("#%d → #%d", r.FromID, r.PositionID)
			}
			b.WriteString(ufmt.Sprintf("| %s %s | %s | %s | %s | `%s` | %d |\n",
				icon(actionIcon(r.Kind)), capitalize(actionLabel(r.Kind)), pos, shortPool(r.PoolPath), recordShort(r), short(r.User.String()), r.Height))
		}
		b.WriteString("\n")
	}
	b.WriteString("<small>Source: [this realm](" + homeLink() + "$source) and [zapmath](/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3). Funnel is an independent project, not affiliated with Gno.land or GnoSwap.</small>\n")
	return b.String()
}

func mathNotes() string {
	return "- **Range:** a band of ±r around the current price becomes ticks with `1.0001^d ≥ 1+r` (upper) and `1.0001^d ≥ 1/(1−r)` (lower), found by binary search on GnoSwap's own tick math, then widened to the pool's tick spacing.\n" +
		"- **Swap share:** with the range's token values v0 (token0 side, priced in token1) and v1, and fee f, Funnel swaps `s = X·v1 / (v1 + v0·(1−f))` of a token0 input, or `s = Y·v0 / (v0 + v1·(1−f))` of a token1 input. All integer Q64.96 math.\n" +
		"- **Two-token inputs:** Rebalance and Compound hold both tokens. With x the token0 side valued in token1 and y the token1 side, Funnel sells token0 worth `(v1·x − v0·y) / (v1 + v0·(1−f))` if positive, otherwise token1 `(v0·y − v1·x) / (v0 + v1·(1−f))`.\n" +
		"- **Exit:** ZapOut prices the principal with GnoSwap's `GetAmountsForLiquidity`, removes all liquidity (uncollected fees included), returns the NFT in the same call and sells the other side with the same price guard.\n" +
		"- **Protection:** the swap's minimum output is the quote at your tick minus your slippage (1 tick = 1 bp).\n"
}

func actionIcon(kind string) string {
	switch kind {
	case "out", "many":
		return "arrow-up-circle"
	case "rebalance":
		return "target"
	case "compound":
		return "refresh"
	case "add":
		return "plus-circle"
	}
	return "arrow-down-circle"
}

// recordShort is the one-cell summary of a record in the activity table.
func recordShort(r ZapRecord) string {
	t0, t1, _ := splitPoolPath(r.PoolPath)
	switch r.Kind {
	case "dust":
		return "fees returned to owner"
	case "out", "many":
		return amountLabel(r.TokenIn, r.AmountIn) + " paid out"
	case "rebalance":
		return ufmt.Sprintf("new band %d → %d", r.TickLower, r.TickUpper)
	case "compound":
		return "fees " + amountLabel(t0, r.Fees0) + " + " + amountLabel(t1, r.Fees1) + " reinvested"
	case "add":
		return "+" + amountLabel(r.TokenIn, r.AmountIn)
	}
	return amountLabel(r.TokenIn, r.AmountIn) + " in"
}

func capitalize(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func plural(n int64, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.FormatInt(n, 10) + " " + noun + "s"
}

// approveURL requests only the quoted input, in base units.
func approveURL(tokenKey string, amount int64) string {
	if (tokenKey != wugnotKey && tokenKey != gnsKey) || amount <= 0 {
		panic("funnel: invalid token approval")
	}
	rlm := tokenKey
	if i := strings.LastIndex(tokenKey, "."); i >= 0 {
		rlm = tokenKey[:i]
	}
	return txlink.Realm(rlm).NewLink("Approve").AddArgs("spender", selfAddr.String(), "amount", i64(amount)).URL()
}

func approveNFTURL(id string) string {
	return txlink.Realm("gno.land/r/gnoswap/gnft").NewLink("Approve").AddArgs("approved", selfAddr.String(), "tid", id).URL()
}

// approvalBlock tells the owner whether Funnel may take the NFT for one call.
func approvalBlock(approved bool, idStr string) string {
	if approved {
		return alert("SUCCESS", "Step 1 done", "Funnel is approved for position #"+idStr+". The approval is used up by this call; approve again before the next one.")
	}
	return alert("WARNING", "Step 1: approve Funnel for #"+idStr, "Funnel takes the NFT only inside the call and hands it back before the call ends.") +
		button(approveNFTURL(idStr), "Approve Funnel for #"+idStr, "") + "\n\n"
}

func gnokeyBlock(code string) string {
	return details("With gnokey", "```\n"+code+"```\n")
}

func backButton() string {
	return button(homeLink(), "Back to Funnel", "outline") + " " + button(homeLink()+":pools", "Pools", "outline") + "\n"
}

// ---------------------------------------------------------------- pools

// maxPools bounds how many pools the pools page reads.
const maxPools = 30

type poolView struct {
	path      string
	t0, t1    string
	fee       uint32
	tick      int32
	liquidity string
	zappable  bool
	tradeable bool
	err       error
}

func renderPools() string {
	var b strings.Builder
	b.WriteString("# " + icon("layers") + " Pools\n\n")
	b.WriteString("Every GnoSwap pool, read live from the chain. Pick one to get a zap quote: Funnel shows what it will swap and mint before you sign.\n\n")

	var paths []string
	pool.GetPools().Iterate("", "", func(key string, _ any) bool {
		paths = append(paths, key)
		return len(paths) >= maxPools
	})
	var ready, other []string
	for _, p := range paths {
		v := readPool(p)
		if v.err == nil && v.zappable && v.tradeable {
			ready = append(ready, poolCard(v))
		} else {
			other = append(other, poolCard(v))
		}
	}
	b.WriteString(ufmt.Sprintf("**%d** pools · **%d** ready to zap\n\n", len(paths), len(ready)))
	if len(ready) > 0 {
		b.WriteString("## " + icon("check-circle") + " Ready to zap\n\n")
		b.WriteString(cards(ready, 3))
	}
	if len(other) > 0 {
		b.WriteString("## " + icon("ban") + " Not zappable yet\n\n")
		b.WriteString("Funnel moves tokens through the token registry (`r/nt/grc20reg`), and a zap needs liquidity to swap against.\n\n")
		b.WriteString(cards(other, 3))
	}
	b.WriteString("## " + icon("calculator") + " Any pair by hand\n\n")
	b.WriteString(quoteForm(wugnotKey, gnsKey, "1000000", "3000", "1000"))
	b.WriteString("\n")
	b.WriteString(backButton())
	return b.String()
}

func readPool(p string) poolView {
	t0, t1, fee := splitPoolPath(p)
	v := poolView{path: p, t0: t0, t1: t1, fee: fee}
	if t0 == "" {
		v.err = ufmt.Errorf("unknown pool path")
		return v
	}
	v.tick, v.err = pool.GetSlot0Tick(p)
	if v.err != nil {
		return v
	}
	v.liquidity, v.err = pool.GetLiquidity(p)
	if v.err != nil {
		return v
	}
	v.zappable = grc20reg.Get(t0) != nil && grc20reg.Get(t1) != nil
	v.tradeable = v.liquidity != "" && v.liquidity != "0"
	return v
}

func poolCard(v poolView) string {
	if v.err != nil {
		return "**" + shortPool(v.path) + "**\n\nUnavailable: " + safeReason(v.err.Error()) + "\n"
	}
	var b strings.Builder
	b.WriteString("**" + symbol(v.t0) + " / " + symbol(v.t1) + "** · " + feeLabel(v.fee) + "\n\n")
	if v.tradeable {
		b.WriteString("1 " + symbol(v.t0) + " ≈ **" + priceAtTick(v.tick, decimalsOf(v.t0), decimalsOf(v.t1)) + " " + symbol(v.t1) + "**\n\n")
		b.WriteString("<small>Liquidity " + compactNumber(v.liquidity) + " · tick " + strconv.Itoa(int(v.tick)) + "</small>\n\n")
	} else {
		b.WriteString("_No liquidity in range._\n\n")
	}
	switch {
	case !v.zappable:
		b.WriteString(icon("warning") + " A token here is not in the token registry.\n")
	case !v.tradeable:
		b.WriteString(icon("warning") + " A zap needs liquidity to swap against.\n")
	default:
		in, other := v.t0, v.t1
		if v.t1 == wugnotKey {
			in, other = v.t1, v.t0
		}
		amount := int64(1)
		for i := 0; i < decimalsOf(in) && amount < 1_000_000_000_000; i++ {
			amount *= 10
		}
		b.WriteString(button(quoteURL(in, other, amount, v.fee, 1000), "Zap "+symbol(in)+" in", "") + "\n")
	}
	return b.String()
}

// ---------------------------------------------------------------- quote

func renderQuote(query string) (out string) {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Quote\n\nCould not read the query: " + safeReason(err.Error()) + "\n"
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
	b.WriteString("# " + icon("calculator") + " Zap quote\n\n")

	amount, err1 := strconv.ParseInt(amountStr, 10, 64)
	fee, err2 := strconv.ParseUint(feeStr, 10, 32)
	rangeBps, err3 := strconv.ParseInt(rangeStr, 10, 64)
	if in == "" || other == "" || err1 != nil || err2 != nil || err3 != nil {
		b.WriteString("Fill in every field, or " + "[pick a pool](" + homeLink() + ":pools).\n\n")
		b.WriteString(quoteForm(in, other, amountStr, feeStr, rangeStr))
		return b.String()
	}

	defer func() {
		if r := recover(); r != nil {
			out = b.String() + alert("CAUTION", "This zap cannot be planned", safeReason(r)) + quoteForm(in, other, amountStr, feeStr, rangeStr)
		}
	}()

	plan := MakePlan(in, amount, other, uint32(fee), rangeBps)

	band := "the full range"
	if rangeBps > 0 {
		band = "±" + bpsLabel(rangeBps) + " around the current price"
	}
	b.WriteString(ufmt.Sprintf("Zap **%s** into **%s**, %s.\n\n", amountLabel(in, amount), shortPool(plan.PoolPath), band))

	var f strings.Builder
	f.WriteString(priceBand(plan.PoolPath, plan.TickLower, plan.TickUpper, plan.CurrentTick, 0, 0))
	f.WriteString("| Detail | Value |\n| --- | --- |\n")
	f.WriteString(ufmt.Sprintf("| Swap first | %s → about %s |\n", amountLabel(in, plan.SwapAmount), amountLabel(other, plan.QuotedOut)))
	f.WriteString(ufmt.Sprintf("| Kept as is | %s |\n", amountLabel(in, amount-plan.SwapAmount)))
	f.WriteString(ufmt.Sprintf("| Position ticks | %d → %d (pool at %d) |\n", plan.TickLower, plan.TickUpper, plan.CurrentTick))
	f.WriteString(ufmt.Sprintf("| Fees counted | %s (pool + router) |\n", pipsLabel(plan.FeePips)))
	b.WriteString(frame(f.String()))
	b.WriteString("<small>The swap quote ignores price impact; Funnel refunds whatever the position does not take.</small>\n\n")

	b.WriteString("## " + icon("lightning") + " Zap now\n\n")
	if in == wugnotKey || in == gnsKey {
		b.WriteString("Approve only **" + amountLabel(in, amount) + "** for this deposit. If you edit the amount, refresh the quote before signing.\n\n")
		b.WriteString(button(approveURL(in, amount), "Approve "+amountLabel(in, amount), "outline") + "\n\n")
	} else {
		b.WriteString("Approve Funnel (`" + selfAddr.String() + "`) for exactly " + i64(amount) + " base units of " + symbol(in) + " before signing.\n\n")
	}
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
	b.WriteString(gnokeyBlock("gnokey maketx call -pkgpath " + pkgPathOf() + " -func ZapIn \\\n" +
		ufmt.Sprintf("  -args %s -args %d -args %s -args %d -args %d -args %d -args 100 -args 0 \\\n", in, amount, other, plan.Fee, rangeBps, plan.CurrentTick) +
		gasFlags))
	b.WriteString(backButton())
	return b.String()
}

// gasFlags ends the gnokey snippets. An action uses about 250M-370M gas.
const gasFlags = "  -gas-fee 500000ugnot -gas-wanted 450000000 -broadcast -chainid <chain> -remote <rpc> <key>\n"

// ---------------------------------------------------------------- exit

func renderExit(query string) (out string) {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Exit\n\nCould not read the query: " + safeReason(err.Error()) + "\n"
	}
	idStr := values.Get("id")
	tokenOut := values.Get("out")

	var b strings.Builder
	b.WriteString("# " + icon("arrow-up-circle") + " Zap out\n\n")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil || tokenOut == "" {
		b.WriteString("Fill in the position ID and the token you want back.\n\n")
		b.WriteString(exitForm(idStr, tokenOut))
		return b.String()
	}

	defer func() {
		if r := recover(); r != nil {
			out = b.String() + alert("CAUTION", "This exit cannot be planned", safeReason(r)) + exitForm(idStr, tokenOut)
		}
	}()

	plan := MakeExitPlan(id, tokenOut)

	b.WriteString(ufmt.Sprintf("Close position **#%d** in **%s** and receive everything in **%s**.\n\n", id, shortPool(plan.PoolPath), symbol(tokenOut)))
	b.WriteString(alert("TIP", "You receive about "+amountLabel(tokenOut, plan.EstimateOut), "Plus the position's uncollected fees, net of GnoSwap's withdrawal fee. The empty NFT comes back to you in the same transaction."))

	var f strings.Builder
	f.WriteString(priceBand(plan.PoolPath, plan.TickLower, plan.TickUpper, plan.CurrentTick, 0, 0))
	f.WriteString("| Detail | Value |\n| --- | --- |\n")
	f.WriteString(ufmt.Sprintf("| Principal now | %s + %s |\n", amountLabel(plan.Token0, plan.Amount0), amountLabel(plan.Token1, plan.Amount1)))
	f.WriteString(ufmt.Sprintf("| Sell | %s → about %s |\n", amountLabel(plan.SellToken, plan.SellAmount), amountLabel(tokenOut, plan.QuotedOut)))
	f.WriteString(ufmt.Sprintf("| Owner | `%s` |\n", plan.Owner.String()))
	f.WriteString(ufmt.Sprintf("| Fees counted | %s (pool + router) |\n", pipsLabel(plan.FeePips)))
	b.WriteString(frame(f.String()))

	b.WriteString("## " + icon("lightning") + " Zap out now\n\n")
	b.WriteString(approvalBlock(plan.Approved, idStr))
	b.WriteString("**Step 2: sign ZapOut.** The form is filled with this plan; only the owner can zap a position out.\n\n")
	b.WriteString("<gno-form exec=\"ZapOut\">\n")
	b.WriteString(input("positionId", idStr, "Position ID"))
	b.WriteString(input("tokenOut", tokenOut, "Token you receive"))
	b.WriteString(input("refTick", strconv.Itoa(int(plan.CurrentTick)), "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString(gnokeyBlock("gnokey maketx call -pkgpath gno.land/r/gnoswap/gnft -func Approve \\\n" +
		ufmt.Sprintf("  -args %s -args %d \\\n", selfAddr.String(), id) +
		"  -gas-fee 100000ugnot -gas-wanted 50000000 -broadcast -chainid <chain> -remote <rpc> <key>\n" +
		"gnokey maketx call -pkgpath " + pkgPathOf() + " -func ZapOut \\\n" +
		ufmt.Sprintf("  -args %d -args %s -args %d -args 100 -args 0 \\\n", id, tokenOut, plan.CurrentTick) +
		gasFlags))
	b.WriteString(backButton())
	return b.String()
}

// ---------------------------------------------------------------- rebalance

func renderRebalance(query string) (out string) {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Rebalance\n\nCould not read the query: " + safeReason(err.Error()) + "\n"
	}
	idStr := values.Get("id")
	rangeStr := values.Get("range")
	if rangeStr == "" {
		rangeStr = "1000"
	}

	var b strings.Builder
	b.WriteString("# " + icon("target") + " Rebalance\n\n")
	id, err1 := strconv.ParseUint(idStr, 10, 64)
	rangeBps, err2 := strconv.ParseInt(rangeStr, 10, 64)
	if err1 != nil || err2 != nil {
		b.WriteString("Fill in the position ID and the new band.\n\n")
		b.WriteString(rebalanceForm(idStr, rangeStr))
		return b.String()
	}

	defer func() {
		if r := recover(); r != nil {
			out = b.String() + alert("CAUTION", "This rebalance cannot be planned", safeReason(r)) + rebalanceForm(idStr, rangeStr)
		}
	}()

	plan := MakeRebalancePlan(id, rangeBps)

	band := "the full range"
	if rangeBps > 0 {
		band = "±" + bpsLabel(rangeBps)
	}
	b.WriteString(ufmt.Sprintf("Move position **#%d** in **%s** to **%s** around the current price, in one transaction.\n\n", id, shortPool(plan.PoolPath), band))
	if plan.InRange {
		b.WriteString(alert("NOTE", "#"+idStr+" is in range", "It is earning fees now. Rebalancing still re-centres it on today's price."))
	} else {
		b.WriteString(alert("WARNING", "#"+idStr+" is out of range", "It earns no fees until the price comes back. Rebalancing moves it to where the price is now."))
	}

	var f strings.Builder
	f.WriteString(priceBand(plan.PoolPath, plan.OldLower, plan.OldUpper, plan.CurrentTick, plan.NewLower, plan.NewUpper))
	f.WriteString("| Detail | Value |\n| --- | --- |\n")
	f.WriteString(ufmt.Sprintf("| Band now (dashed) | ticks %d → %d |\n", plan.OldLower, plan.OldUpper))
	f.WriteString(ufmt.Sprintf("| New band (green) | ticks %d → %d |\n", plan.NewLower, plan.NewUpper))
	f.WriteString(ufmt.Sprintf("| Principal now | %s + %s |\n", amountLabel(plan.Token0, plan.Amount0), amountLabel(plan.Token1, plan.Amount1)))
	sold, bought := plan.Token1, plan.Token0
	if plan.ZeroForOne {
		sold, bought = plan.Token0, plan.Token1
	}
	if plan.SwapAmount > 0 {
		f.WriteString(ufmt.Sprintf("| Swap | %s → about %s |\n", amountLabel(sold, plan.SwapAmount), amountLabel(bought, plan.QuotedOut)))
	} else {
		f.WriteString("| Swap | none needed |\n")
	}
	f.WriteString(ufmt.Sprintf("| Fees counted | %s (pool + router) |\n", pipsLabel(plan.FeePips)))
	b.WriteString(frame(f.String()))
	b.WriteString("<small>Uncollected fees go into the new position too. You get a new position NFT; the old one comes back to you empty. Leftovers are refunded.</small>\n\n")

	b.WriteString("## " + icon("lightning") + " Rebalance now\n\n")
	b.WriteString(approvalBlock(plan.Approved, idStr))
	b.WriteString("**Step 2: sign Rebalance.** The form is filled with this plan.\n\n")
	b.WriteString("<gno-form exec=\"Rebalance\">\n")
	b.WriteString(input("positionId", idStr, "Position ID"))
	b.WriteString(input("rangeBps", strconv.FormatInt(rangeBps, 10), "New band in bps (0 = full range)"))
	b.WriteString(input("refTick", strconv.Itoa(int(plan.CurrentTick)), "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString(ufmt.Sprintf("Other bands: [±3%%](%s) · [±10%%](%s) · [±25%%](%s) · [full range](%s)\n\n",
		rebalanceURL(id, 300), rebalanceURL(id, 1000), rebalanceURL(id, 2500), rebalanceURL(id, 0)))
	b.WriteString(gnokeyBlock("gnokey maketx call -pkgpath " + pkgPathOf() + " -func Rebalance \\\n" +
		ufmt.Sprintf("  -args %d -args %d -args %d -args 100 -args 0 \\\n", id, rangeBps, plan.CurrentTick) +
		gasFlags))
	b.WriteString(backButton())
	return b.String()
}

// ---------------------------------------------------------------- wallet

type posView struct {
	id        uint64
	poolPath  string
	lower     int32
	upper     int32
	liquidity string
	owner     address
	err       error
}

func readPosition(id uint64) posView {
	v := posView{id: id}
	if v.poolPath, v.err = position.GetPositionPoolKey(id); v.err != nil {
		return v
	}
	if v.lower, v.upper, v.err = position.GetPositionTicks(id); v.err != nil {
		return v
	}
	if v.liquidity, v.err = position.GetPositionLiquidity(id); v.err != nil {
		return v
	}
	v.owner, v.err = position.GetPositionOwner(id)
	return v
}

func renderWallet(query string) string {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Wallet\n\nCould not read the query: " + safeReason(err.Error()) + "\n"
	}
	addrStr := strings.TrimSpace(values.Get("addr"))
	var b strings.Builder
	b.WriteString("# " + icon("wallet") + " Your positions\n\n")
	addr := address(addrStr)
	if addrStr == "" || !addr.IsValid() {
		b.WriteString("Enter a wallet address to see the positions Funnel minted for it.\n\n")
		b.WriteString(walletForm(addrStr))
		return b.String()
	}
	ids := PositionsOf(addr)
	if len(ids) == 0 {
		b.WriteString("`" + addrStr + "`\n\n")
		b.WriteString(alert("NOTE", "No positions yet", "Funnel has not minted a position for this wallet."))
		b.WriteString(button(homeLink()+":pools", "Zap in", "") + "\n\n")
		b.WriteString(walletForm(""))
		return b.String()
	}

	var open []string
	var closedRows strings.Builder
	closed := 0
	shown := 0
	for i := len(ids) - 1; i >= 0 && shown < maxWalletRows; i-- {
		shown++
		v := readPosition(ids[i])
		switch {
		case v.err != nil:
			closed++
			closedRows.WriteString(ufmt.Sprintf("| #%d | | unavailable: %s |\n", v.id, safeReason(v.err.Error())))
		case v.liquidity == "" || v.liquidity == "0":
			closed++
			closedRows.WriteString(ufmt.Sprintf("| #%d | %s | closed (ticks %d → %d) |\n", v.id, shortPool(v.poolPath), v.lower, v.upper))
		case v.owner != addr:
			closed++
			closedRows.WriteString(ufmt.Sprintf("| #%d | %s | held by `%s` |\n", v.id, shortPool(v.poolPath), short(v.owner.String())))
		default:
			open = append(open, positionCard(v))
		}
	}
	b.WriteString(ufmt.Sprintf("`%s` · **%d** open · %d closed or moved\n\n", addrStr, len(open), closed))
	if len(open) == 0 {
		b.WriteString(alert("NOTE", "No open positions", "Every position Funnel minted for this wallet is closed or held elsewhere."))
		b.WriteString(button(homeLink()+":pools", "Zap in", "") + "\n\n")
	}
	for _, c := range open {
		b.WriteString(c)
	}
	if closed > 0 {
		b.WriteString(details(plural(int64(closed), "closed or moved position"), "| Position | Pool | State |\n| --- | --- | --- |\n"+closedRows.String()))
	}
	if len(ids) > maxWalletRows {
		b.WriteString(ufmt.Sprintf("<small>%d older positions not shown.</small>\n\n", len(ids)-maxWalletRows))
	}
	b.WriteString(walletForm(""))
	b.WriteString("\n")
	b.WriteString(backButton())
	return b.String()
}

// positionCard renders an open position the wallet owns, with its actions.
func positionCard(v posView) string {
	t0, t1, _ := splitPoolPath(v.poolPath)
	tick, err := pool.GetSlot0Tick(v.poolPath)
	if err != nil {
		return frame(ufmt.Sprintf("**#%d** · unavailable: %s\n", v.id, safeReason(err.Error())))
	}
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(v.poolPath)
	if err != nil {
		return frame(ufmt.Sprintf("**#%d** · unavailable: %s\n", v.id, safeReason(err.Error())))
	}
	amt0, amt1 := principal(u256.MustFromDecimal(sqrtStr), v.lower, v.upper, v.liquidity)
	status := icon("check-circle") + " In range, earning fees"
	if tick < v.lower || tick >= v.upper {
		status = icon("warning") + " **Out of range**, earning no fees"
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("**#%d · %s** · %s\n\n", v.id, shortPool(v.poolPath), status))
	b.WriteString(priceBand(v.poolPath, v.lower, v.upper, tick, 0, 0))
	b.WriteString("Worth now **" + amountLabel(t0, amt0) + " + " + amountLabel(t1, amt1) + "**, uncollected fees on top.\n\n")
	primary := button(compoundURL(v.id), "Compound", "")
	if tick < v.lower || tick >= v.upper {
		primary = button(rebalanceURL(v.id, 1000), "Rebalance", "")
	}
	b.WriteString(primary + " " +
		button(exitURL(v.id, t0), "Exit to "+symbol(t0), "outline") + " " +
		button(exitURL(v.id, t1), "Exit to "+symbol(t1), "outline") + " " +
		button(rebalanceURL(v.id, 300), "Rebalance ±3%", "outline") + "\n")
	return frame(b.String())
}

// ---------------------------------------------------------------- compound

// renderCompound shows a position's state with prefilled Compound and AddTo
// actions. It reports problems as text and never recovers from a panic.
func renderCompound(query string) string {
	values, err := url.ParseQuery(query)
	if err != nil {
		return "# Compound\n\nBad query.\n\n" + compoundForm("")
	}
	idStr := values.Get("id")
	var b strings.Builder
	b.WriteString("# " + icon("refresh") + " Compound\n\n")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		b.WriteString("Enter a position ID.\n\n")
		b.WriteString(compoundForm(""))
		return b.String()
	}
	plan, err := compoundPlan(id)
	if err != nil {
		b.WriteString(alert("CAUTION", "This position cannot be compounded", safeReason(err.Error())))
		b.WriteString(compoundForm(idStr))
		return b.String()
	}
	t0, t1 := plan.Token0, plan.Token1
	amt0, amt1 := principal(u256.MustFromDecimal(plan.SqrtPriceX96), plan.TickLower, plan.TickUpper, plan.Liquidity)
	b.WriteString(ufmt.Sprintf("Put the fees of **#%d** in **%s** back into the same position, or add one more token to it. Same NFT, more liquidity.\n\n", id, shortPool(plan.PoolPath)))
	if !plan.InRange {
		b.WriteString(alert("WARNING", "#"+idStr+" is out of range", "It earns no new fees. [Rebalance it]("+rebalanceURL(id, 1000)+") first."))
	}

	var f strings.Builder
	f.WriteString(priceBand(plan.PoolPath, plan.TickLower, plan.TickUpper, plan.CurrentTick, 0, 0))
	f.WriteString("| Detail | Value |\n| --- | --- |\n")
	f.WriteString(ufmt.Sprintf("| Owner | `%s` |\n", plan.Owner.String()))
	f.WriteString("| Worth now | " + amountLabel(t0, amt0) + " + " + amountLabel(t1, amt1) + " (uncollected fees on top) |\n")
	f.WriteString(ufmt.Sprintf("| Ticks | %d → %d (pool at %d) |\n", plan.TickLower, plan.TickUpper, plan.CurrentTick))
	b.WriteString(frame(f.String()))

	tick := strconv.Itoa(int(plan.CurrentTick))
	b.WriteString(approvalBlock(plan.Approved, idStr))
	b.WriteString("## " + icon("refresh") + " Compound fees\n\n")
	b.WriteString("If fees alone are too small to reinvest without swapping below the minimum, they return to your wallet. Network fees still apply.\n\n")
	b.WriteString("<gno-form exec=\"Compound\">\n")
	b.WriteString(input("positionId", idStr, "Position ID"))
	b.WriteString(input("refTick", tick, "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString("## " + icon("plus-circle") + " Add one token\n\n")
	b.WriteString("Approve only the amount you plan to add. The position's fees are added too.\n\n")
	b.WriteString("<gno-form exec=\"AddTo\">\n")
	b.WriteString(input("positionId", idStr, "Position ID"))
	b.WriteString(input("tokenIn", t0, "Token you add: "+t0+" or "+t1))
	b.WriteString(input("amountIn", "1000000", "Amount in base units"))
	b.WriteString(input("refTick", tick, "Quoted tick"))
	b.WriteString(input("slippageBps", "100", "Slippage in bps (100 = 1%)"))
	b.WriteString(input("deadline", "0", "Deadline, unix seconds (0 = 5 minutes)"))
	b.WriteString("</gno-form>\n\n")
	b.WriteString(gnokeyBlock("gnokey maketx call -pkgpath " + pkgPathOf() + " -func Compound \\\n" +
		"  -args " + idStr + " -args " + tick + " -args 100 -args 0 \\\n" + gasFlags))
	b.WriteString(details("How Compound works", "Funnel takes the NFT only inside the call, collects its fees as owner, swaps them into the range's ratio, adds them with IncreaseLiquidity, hands the NFT back and refunds what the range could not take. The NFT approval is used up by the transfer. Approve this NFT again for your next action.\n"))
	b.WriteString(backButton())
	return b.String()
}

// The native planner needs no connected wallet. Only a successful, valid
// quote can produce a transaction form. A copied strategy always re-quotes.
func renderBlocks(query string) (out string) {
	head := "# " + icon("calculator") + " Block planner\n\n**wugnot / GNS · 0.30%** · One swap at most\n\n"
	q, err := url.ParseQuery(query)
	if err != nil {
		return head + alert("CAUTION", "Invalid query", "Check the URL and try again.") + backButton()
	}
	amount, band, weights := q.Get("amount"), q.Get("range"), q.Get("weights")
	in, other := wugnotKey, gnsKey
	if q.Get("asset") == "GNS" {
		in, other = other, in
	} else if q.Get("asset") != "" && q.Get("asset") != "wugnot" {
		return head + alert("CAUTION", "Invalid input", "Choose wugnot or GNS.") + backButton()
	}
	if amount == "" {
		amount = "2000000"
	}
	if band == "" {
		band = "1000"
	}
	if weights == "" {
		weights = "1,4,1"
	}
	n, err1 := strconv.ParseInt(amount, 10, 64)
	width, err2 := strconv.ParseInt(band, 10, 64)
	if err1 != nil || err2 != nil || n <= 0 || width < 0 || width > 9900 || len(weights) > 35 || strings.Trim(weights, "0123456789,") != "" {
		return head + alert("CAUTION", "Invalid input", "Use a positive amount, 0–9900 bps and integer weights.") + backButton()
	}
	head += "Choose 3, 5 or 9 weights. A zero skips that range. Weights of 1,4,1 assign two thirds to the middle.\n\n" +
		"<gno-form path=\"blocks\">\n" + input("asset", symbol(in), "wugnot or GNS") +
		input("amount", i64(n), "Base units (one token = 1000000)") +
		input("range", i64(width), "Range in basis points (1000 = ±10%)") +
		input("weights", weights, "Weights from 0 to 100") + "</gno-form>\n\n"
	defer func() {
		if r := recover(); r != nil {
			out = head + alert("CAUTION", "No plan available", safeReason(r)) + backButton()
		}
	}()
	plan := MakeBlockPlan(in, n, other, 3000, width, weights)
	return head + blocksQuote(plan, in, other, n, width, weights) + backButton()
}

func blocksQuote(plan BlockPlan, in, other string, n, band int64, weights string) string {
	count := 0
	for _, row := range plan.Blocks {
		if row.Budget != 0 {
			count++
		}
	}
	head := ufmt.Sprintf("## %s → %d NFTs\n\n", amountLabel(in, n), count) + blockTable(plan, in, other)
	if plan.Swap > 0 && plan.RouteOut < 1 {
		return head + alert("CAUTION", "No swap quote", "Increase the deposit or refresh.")
	}
	return head + "Each funded range must use at least 95% of its value after the swap. Unused tokens return to you. Refresh after approving.\n\n" +
		button(approveURL(in, n), "Approve "+amountLabel(in, n), "outline") + "\n\n" +
		"<gno-form exec=\"ZapInBlocks\">\n" +
		input("tokenIn", in, "Deposit token") + input("amountIn", i64(n), "Deposit in base units") +
		input("tokenOther", other, "Other token") + input("fee", "3000", "Fee tier") +
		input("rangeBps", i64(band), "Range") + input("weights", weights, "Relative weights") +
		input("refTick", itoa(int(plan.Tick)), "Quoted tick") + input("slippageBps", "100", "Slippage in bps") +
		input("deadline", "0", "Unix seconds, 0 for five minutes") + "</gno-form>\n\n"
}

func blockTable(plan BlockPlan, in, other string) string {
	var b strings.Builder
	b.WriteString("| Price ticks | Budget (" + symbol(in) + ") | Swap (" + symbol(in) + ") |\n| --- | ---: | ---: |\n")
	for _, row := range plan.Blocks {
		label := ""
		if row.Lower <= plan.Tick && plan.Tick < row.Upper {
			label = " · spot"
		}
		b.WriteString(ufmt.Sprintf("| %d → %d%s | %s | %s |\n", row.Lower, row.Upper, label, formatDecimal(row.Budget, 6), formatDecimal(row.Swap, 6)))
	}
	b.WriteString("\n**Estimated swap** " + formatDecimal(plan.Swap, 6) + " " + symbol(in) + " → " + formatDecimal(plan.RouteOut, 6) + " " + symbol(other) + "\n")
	return frame(b.String())
}
