package lastcall

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// renderPit is the home page: the hero card, "pick a side", how it works
// and the full menu of bets.
func renderPit(_ *mux.Request) string {
	var b strings.Builder
	b.WriteString(heroCard(96) + "\n\n")
	b.WriteString("*Bet on where **ALE**, a simulated asset, will be in a few bells. Every bet has a fixed cost and a capped win, the house always has the money to pay you, and the whole price path was sealed on-chain before the first trade.*\n\n")

	up, down, calm := pickSide("up"), pickSide("down"), pickSide("calm")
	if up != nil && down != nil {
		b.WriteString("## Pick a side\n\n<gno-columns>\n")
		b.WriteString(sideCard("ALE GOES UP", up))
		b.WriteString("<gno-columns-sep />\n")
		b.WriteString(sideCard("ALE GOES DOWN", down))
		if calm != nil {
			b.WriteString("<gno-columns-sep />\n")
			b.WriteString(sideCard("ALE STAYS CALM", calm))
		}
		b.WriteString("</gno-columns>\n\n")
	}

	b.WriteString("## How it works\n\n<gno-columns>\n")
	b.WriteString("**1 · Pick a bet**\n\nUp or down, a level, a deadline. You see the price, the max win and the odds before you pay.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**2 · Pay once**\n\nOne click opens a pre-filled transaction: sign it with your wallet. That price is all you can lose.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**3 · Sell or collect**\n\nSell back any time before the deadline, or claim your winnings from your portfolio after it.\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## The menu\n\n")
	b.WriteString(ufmt.Sprintf("Prices in GNOT per contract. Each point ALE ends past the level (or, for 🔵 calm bets, closer to the center) pays %s GNOT, up to the max win. **Odds** is the model's chance that the bet pays something. Tap a bet for its chart and scenarios.\n\n", fmtShort(pointValue)))
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		e := firstExpiryOf(v.(*avl.Tree))
		b.WriteString(ufmt.Sprintf("### ⏱ Tick %d · %s\n\n", e, expiryETA(e)))
		b.WriteString("| Bet | You pay | Max win | Odds | Buy |\n|---|---|---|---|---|\n")
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			if !isTradable(s) {
				return false
			}
			ask, _ := quote(s)
			b.WriteString(ufmt.Sprintf("| %s [%s](%s) | **%s** | %s · %s | %s | [×1](%s) · [×5](%s) |\n",
				dot(s), label(s), seriesLink(s), fmtShort(ask), fmtShort(s.MaxPayout()), multiple(s, ask),
				pct(chanceToPay(s)), buyLink(s, 1), buyLink(s, 5)))
			return false
		})
		b.WriteString("\n")
		return false
	})
	b.WriteString("## Volatility desk\n\n" + volCard() + "\n\n")
	b.WriteString("> [!TIP]\n> New to options? [Options 101](" + link("learn") + ") explains everything in six short lessons, with this market's live numbers.\n")
	return b.String()
}

func firstExpiryOf(ids *avl.Tree) int64 {
	var e int64
	ids.Iterate("", "", func(id string, _ any) bool {
		e = getSeries(id).Expiry
		return true
	})
	return e
}

// pickSide returns the at-the-money series of the soonest expiry at least 3
// ticks away, so a newcomer's first bet does not expire in a minute.
func pickSide(kind string) *Series {
	var best *Series
	bestDist := math.Inf(1)
	byExpiry.Iterate(padTick(currentTick+3), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			if kindOf(s) == kind && isTradable(s) {
				if d := math.Abs(float64(s.K) - spotALE()); d < bestDist {
					best, bestDist = s, d
				}
			}
			return false
		})
		return best != nil
	})
	return best
}

// kindOf is "up", "down" or "calm".
func kindOf(s *Series) string {
	switch {
	case s.IsFly:
		return "calm"
	case s.IsCall:
		return "up"
	}
	return "down"
}

func sideCard(title string, s *Series) string {
	ask, _ := quote(s)
	return ufmt.Sprintf("%s\n\n<gno-button href=\"%s\" label=\"Buy 1 for %s GNOT\" />\n\n[Scenarios and chart →](%s)\n",
		ticket(s, title), buyLink(s, 1), fmtShort(ask), seriesLink(s))
}

// renderSeries shows one series: its key numbers, the profit and loss
// chart, what-if scenarios, trade buttons and the Greeks.
// Query: ?qty=1..50 and ?at=<price> (within ±50% of spot).
func renderSeries(req *mux.Request) string {
	s := getSeries(req.GetVar("id"))
	if s == nil {
		return "## Unknown series\n\n[Back to the Pit](" + link("") + ")\n"
	}
	qty := clampInt(req.Query.Get("qty"), 1, maxQtyPerTx, 1)
	arrow, _ := kindMark(s)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s %s · tick %d\n\n%s\n\n", arrow, label(s), s.Expiry, explain(s)))

	if s.Settled {
		b.WriteString(ufmt.Sprintf("> [!NOTE]\n> Settled at tick %d with ALE at **%s**: each contract pays **%s GNOT**. Holders collect with [Claim](%s).\n\n",
			s.Expiry, fmtALE(s.SettlePx), fmtGNOT(s.PayoutPer), txlink.Call("Claim")))
		b.WriteString(payoffChart(s, 1, 0, s.SettlePx) + "\n")
		return b.String()
	}
	if s.Refundable {
		b.WriteString("> [!CAUTION]\n> The market was abandoned before expiry: holders get their premium back with [Claim](" + txlink.Call("Claim") + ").\n")
		return b.String()
	}

	ask, bid := quote(s)
	cost := ask * qty
	spotMicro := priceMicro
	atMicro := clampInt(req.Query.Get("at"), spotMicro/2/microPerALE, spotMicro*3/2/microPerALE, 0) * microPerALE

	c := newCanvas(720, 104)
	_, col := kindMark(s)
	c.tiles(14, 76, []string{"You pay", "Max win", "Best case", "Breakeven", "Odds of profit", "Deadline"},
		[]string{fmtShort(cost), fmtShort(s.MaxPayout() * qty), multiple(s, ask), breakevenText(s, ask),
			pct(chanceToProfit(s, ask)), expiryETA(s.Expiry)},
		[]string{uiText, col, uiAmber, uiText, uiText, uiText})
	b.WriteString(c.image("key numbers") + "\n\n")

	b.WriteString(ufmt.Sprintf("**%d contract(s)** cost **%s GNOT** now and pay at most **%s GNOT** at %s.\n\n",
		qty, fmtGNOT(cost), fmtGNOT(s.MaxPayout()*qty), expiryText(s.Expiry)))
	b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Buy %d for %s GNOT\" />\n\n", buyLink(s, qty), qty, fmtShort(cost)))

	var sizes []string
	for _, q := range []int64{1, 5, 10, 25} {
		if q == qty {
			sizes = append(sizes, ufmt.Sprintf("**%d**", q))
		} else {
			sizes = append(sizes, ufmt.Sprintf("[%d](%s?qty=%d)", q, seriesLink(s), q))
		}
	}
	b.WriteString("**Size:** " + strings.Join(sizes, " · ") + "\n\n")

	b.WriteString("## What could happen?\n\n")
	b.WriteString(payoffChart(s, qty, cost, atMicro) + "\n\n")
	if atMicro > 0 {
		pay := intrinsicPayout(s, atMicro) * qty
		verdict := "you would lose your premium"
		if pay > cost {
			verdict = "you would make " + fmtSignedGNOT(pay-cost) + " GNOT (" + fmtPct(pay-cost, cost) + ")"
		} else if pay > 0 {
			verdict = "you would get part of your premium back: " + fmtSignedGNOT(pay-cost) + " GNOT"
		}
		b.WriteString(ufmt.Sprintf("> [!TIP]\n> **What if ALE ends at %s?** You would receive %s GNOT for %s GNOT paid: %s.\n\n",
			fmtALE(atMicro), fmtGNOT(pay), fmtGNOT(cost), verdict))
	}
	atm, step := strikeGrid()
	var scen []string
	for k := int64(-3); k <= 3; k++ {
		at := atm + k*step
		if at > 0 {
			scen = append(scen, ufmt.Sprintf("[%d](%s?qty=%d&at=%d)", at, seriesLink(s), qty, at))
		}
	}
	b.WriteString("**What if ALE ends at** " + strings.Join(scen, " · ") + "\n\n")

	b.WriteString("## Changed your mind?\n\n")
	b.WriteString(ufmt.Sprintf("The house buys back at any time before the deadline. Right now it pays **%s GNOT** for %d contract(s): [Sell %d back](%s).\n\n",
		fmtShort(bid*qty), qty, qty, sellLink(s, qty)))

	g := seriesGreeks(s, spotALE(), sigma, float64(ticksLeft(s)))
	pv := float64(pointValue*qty) / 1e6
	b.WriteString("## Greeks\n\n| | Value | In plain words |\n|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Delta | %s GNOT | gain if ALE rises by 1 point now |\n", trimFloat4(g.Delta*pv)))
	b.WriteString(ufmt.Sprintf("| Gamma | %s GNOT | how fast delta changes per point |\n", trimFloat4(g.Gamma*pv)))
	b.WriteString(ufmt.Sprintf("| Theta | %s GNOT | change in value after one more bell, all else equal |\n", trimFloat4(g.Theta*pv)))
	b.WriteString(ufmt.Sprintf("| Vega | %s GNOT | gain if volatility rose by 1%% of its value |\n", trimFloat4(g.Vega*sigma*0.01*pv)))
	b.WriteString(ufmt.Sprintf("\nFair value %s GNOT · house quote %s / %s GNOT · open interest %d\n",
		fmtGNOT(midValue(s)*qty), fmtGNOT(bid*qty), fmtGNOT(ask*qty), s.OpenQty))
	return b.String()
}

// renderTrader is a portfolio. gnoweb has no session, so the address is in
// the URL: replace it with yours.
func renderTrader(req *mux.Request) string {
	raw := req.GetVar("addr")
	if !isAddress(raw) {
		return "# 📒 Your portfolio\n\ngnoweb does not know who you are, so your address goes in the URL. Copy it from your wallet and open:\n\n`" + link("trader/g1...") + "`\n\nOr browse the [Leaderboard](" + link("leaderboard") + ") and open any trader.\n"
	}
	who := address(raw)
	var b strings.Builder
	b.WriteString("# 📒 Portfolio of " + shortAddr(who) + "\n\n")
	if who == botAddr {
		b.WriteString("*Barnaby is the demo bot that keeps the bar lively. He does not know the future.*\n\n")
	}

	var rows []string
	var markTotal, costTotal, owed int64
	var delta float64
	if v := traderIndex.Get(raw); v != nil {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			p := getPosition(who, id)
			var mark int64
			action := ""
			switch {
			case s.Settled:
				mark = s.PayoutPer * p.Qty
				owed += mark
				action = "settled, claim"
			case s.Refundable:
				mark = p.CostBasis
				owed += mark
				action = "refund, claim"
			default:
				mark = midValue(s) * p.Qty
				g := seriesGreeks(s, spotALE(), sigma, float64(ticksLeft(s)))
				delta += g.Delta * float64(pointValue*p.Qty) / 1e6
				action = "[Sell all](" + sellLink(s, p.Qty) + ")"
			}
			markTotal += mark
			costTotal += p.CostBasis
			rows = append(rows, ufmt.Sprintf("| %s [%s](%s) | %d | %s | %s | %s | %s |",
				dot(s), label(s)+" · T"+itoa(s.Expiry), seriesLink(s), p.Qty, fmtShort(p.CostBasis), fmtShort(mark),
				signedShort(mark-p.CostBasis), action))
			return false
		})
	}
	st := getStatsRO(who)
	c := newCanvas(720, 104)
	c.tiles(14, 76, []string{"Worth now", "Open P&L", "Ready to claim", "Realized P&L"},
		[]string{fmtShort(markTotal - owed), signedShort(markTotal - costTotal), fmtShort(owed), signedShort(st.Received - st.Paid)},
		[]string{uiText, pnlColor(markTotal - costTotal), uiAmber, pnlColor(st.Received - st.Paid)})
	b.WriteString(c.image("portfolio summary") + "\n\n")
	if owed > 0 {
		b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Claim %s GNOT\" />\n\n", txlink.Call("Claim"), fmtShort(owed)))
	}
	if n := sharesOf(who); n > 0 {
		bk := houseBook()
		worth := mulDiv(n, maxInt(bk.Equity, 0), totalShares)
		b.WriteString(ufmt.Sprintf("### 🏦 Your slice of the house\n\n**%s shares** (%s of the house), worth **%s GNOT** now.\n\n", fmtShort(n), fmtPct(n, totalShares)[1:], fmtShort(worth)))
		b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Withdraw everything\" /> [Withdraw half](%s)\n\n",
			txlink.Call("Withdraw", "n", itoa(n)), txlink.Call("Withdraw", "n", itoa(n/2))))
	}
	if len(rows) == 0 {
		b.WriteString("No open positions. [Pick a side in the Pit](" + link("") + ").\n\n")
	} else {
		b.WriteString("| Position | Qty | Paid | Worth now | P&L | |\n|---|---|---|---|---|---|\n")
		b.WriteString(strings.Join(rows, "\n") + "\n\n")
		b.WriteString(ufmt.Sprintf("Amounts in GNOT. If ALE rises by 1 point now, your open positions gain about %s GNOT (delta).\n\n", trimFloat4(delta)))
	}
	b.WriteString(ufmt.Sprintf("**Realized P&L %s GNOT** over %d trades.\n", fmtSignedGNOT(st.Received-st.Paid), st.Trades))
	return b.String()
}

// getStatsRO reads stats without creating an entry (Render must not write).
func getStatsRO(who address) TraderStats {
	if v := stats.Get(who.String()); v != nil {
		return *v.(*TraderStats)
	}
	return TraderStats{}
}

// clampInt parses a query value; anything invalid gives def.
func clampInt(raw string, lo, hi, def int64) int64 {
	n, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || n < lo || n > hi {
		return def
	}
	return n
}

func trimFloat4(v float64) string {
	return strconv.FormatFloat(math.Round(v*10_000)/10_000, 'f', -1, 64)
}
