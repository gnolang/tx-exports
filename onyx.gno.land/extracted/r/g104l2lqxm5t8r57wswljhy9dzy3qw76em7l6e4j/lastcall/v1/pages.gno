package lastcall

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// renderPit is the home page: price, chart, "pick a side" and the chain.
func renderPit(_ *mux.Request) string {
	var b strings.Builder
	b.WriteString("# 🍺 Last Call\n\n*The options pit of the Gnome Tavern. Bet on ALE with capped call and put spreads, priced by Black-Scholes in pure Gno. Its whole price path was sealed on-chain before the first trade.*\n\n")

	change := ""
	if currentTick > 0 {
		prev := int64(priceAt(currentTick-1) * microPerALE)
		arrow := "▲"
		if priceMicro < prev {
			arrow = "▼"
		}
		change = ufmt.Sprintf(" %s %s since the last bell", arrow, fmtPct(priceMicro-prev, prev))
	}
	b.WriteString(ufmt.Sprintf("## ALE %s%s · tick %d\n\n", fmtALE(priceMicro), change, currentTick))
	b.WriteString(priceChart(96) + "\n\n")

	up, down := pickSide(true), pickSide(false)
	if up != nil && down != nil {
		b.WriteString("## Pick a side\n\n<gno-columns>\n")
		b.WriteString(sideCard("🟢 ALE goes up", up))
		b.WriteString("<gno-columns-sep />\n")
		b.WriteString(sideCard("🔴 ALE goes down", down))
		b.WriteString("</gno-columns>\n\n")
	}

	b.WriteString("## The chain\n\n")
	b.WriteString("Prices are per contract, in GNOT. **Ask** is what you pay, **bid** is what the house pays you back. **Δ** is how much the contract gains when ALE rises by 1 point.\n\n")
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		b.WriteString("### Expires at " + expiryText(firstExpiryOf(v.(*avl.Tree))) + "\n\n")
		b.WriteString("| Bet | Max win | Ask | Bid | Δ | |\n|---|---|---|---|---|---|\n")
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			if !isTradable(s) {
				return false
			}
			ask, bid := quote(s)
			g := optmath.SpreadGreeks(s.IsCall, spotALE(), float64(s.K), float64(s.L), sigma, float64(ticksLeft(s)))
			b.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s | %s | %s | [Buy 1](%s) · [Buy 5](%s) |\n",
				label(s), seriesLink(s), fmtGNOT(s.MaxPayout()), fmtGNOT(ask), fmtGNOT(bid),
				trimFloat4(g.Delta*float64(pointValue)/1e6), buyLink(s, 1), buyLink(s, 5)))
			return false
		})
		b.WriteString("\n")
		return false
	})
	b.WriteString("New to options? Start with [Learn](" + link("learn") + "): five short lessons that use this market's live numbers.\n")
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
func pickSide(isCall bool) *Series {
	var best *Series
	bestDist := math.Inf(1)
	byExpiry.Iterate(padTick(currentTick+3), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			if s.IsCall == isCall && isTradable(s) {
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

func sideCard(title string, s *Series) string {
	ask, _ := quote(s)
	return ufmt.Sprintf("### %s\n\n**%s** at %s\n\nYou pay **%s GNOT**, you can win up to **%s GNOT**.\n\n<gno-button href=\"%s\" label=\"Buy 1 for %s GNOT\" />\n\n[What could happen?](%s)\n",
		title, label(s), expiryText(s.Expiry), fmtGNOT(ask), fmtGNOT(s.MaxPayout()),
		buyLink(s, 1), fmtGNOT(ask), seriesLink(s))
}

// renderSeries shows one series: payoff chart, what-if scenarios, Greeks
// and trade links. Query: ?qty=1..50 and ?at=<price> (within ±50% of spot).
func renderSeries(req *mux.Request) string {
	s := getSeries(req.GetVar("id"))
	if s == nil {
		return "## Unknown series\n\n[Back to the Pit](" + link("") + ")\n"
	}
	qty := clampInt(req.Query.Get("qty"), 1, maxQtyPerTx, 1)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s · tick %d\n\n%s\n\n", label(s), s.Expiry, explain(s)))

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

	b.WriteString(ufmt.Sprintf("**%d contract(s)** cost **%s GNOT** now and pay at most **%s GNOT** at %s.\n\n",
		qty, fmtGNOT(cost), fmtGNOT(s.MaxPayout()*qty), expiryText(s.Expiry)))
	b.WriteString(payoffChart(s, qty, cost, atMicro) + "\n\n")
	b.WriteString("*Amber: your profit or loss at expiry. Blue: what the position would be worth today if ALE jumped there.*\n\n")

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
	var sizes []string
	for _, q := range []int64{1, 5, 10, 25} {
		sizes = append(sizes, ufmt.Sprintf("[%d](%s?qty=%d)", q, seriesLink(s), q))
	}
	b.WriteString("**Size:** " + strings.Join(sizes, " · ") + "\n\n")

	b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Buy %d for %s GNOT\" />\n\n", buyLink(s, qty), qty, fmtGNOT(cost)))
	b.WriteString(ufmt.Sprintf("Already holding it? [Sell %d back for %s GNOT](%s).\n\n", qty, fmtGNOT(bid*qty), sellLink(s, qty)))

	g := optmath.SpreadGreeks(s.IsCall, spotALE(), float64(s.K), float64(s.L), sigma, float64(ticksLeft(s)))
	pv := float64(pointValue*qty) / 1e6
	b.WriteString("### Greeks\n\n| | Value | In plain words |\n|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Delta | %s GNOT | gain if ALE rises by 1 point now |\n", trimFloat4(g.Delta*pv)))
	b.WriteString(ufmt.Sprintf("| Gamma | %s GNOT | how fast delta changes per point |\n", trimFloat4(g.Gamma*pv)))
	b.WriteString(ufmt.Sprintf("| Theta | %s GNOT | change in value after one more bell, all else equal |\n", trimFloat4(g.Theta*pv)))
	b.WriteString(ufmt.Sprintf("| Vega | %s GNOT | gain if volatility rose by 1%% of its value |\n", trimFloat4(g.Vega*sigma*0.01*pv)))
	b.WriteString(ufmt.Sprintf("\nFair value %s GNOT · open interest %d · house quote %s / %s GNOT\n",
		fmtGNOT(midValue(s)*qty), s.OpenQty, fmtGNOT(bid*qty), fmtGNOT(ask*qty)))
	return b.String()
}

// renderTrader is a portfolio. gnoweb has no session, so the address is in
// the URL: replace it with yours.
func renderTrader(req *mux.Request) string {
	raw := req.GetVar("addr")
	if !isAddress(raw) {
		return "# 📒 Your portfolio\n\nPut your address in the URL: `" + link("trader/g1...") + "`.\n"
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
				g := optmath.SpreadGreeks(s.IsCall, spotALE(), float64(s.K), float64(s.L), sigma, float64(ticksLeft(s)))
				delta += g.Delta * float64(pointValue*p.Qty) / 1e6
				action = "[Sell all](" + sellLink(s, p.Qty) + ")"
			}
			markTotal += mark
			costTotal += p.CostBasis
			rows = append(rows, ufmt.Sprintf("| [%s](%s) | %d | %s | %s | %s | %s |",
				label(s)+" · T"+itoa(s.Expiry), seriesLink(s), p.Qty, fmtGNOT(p.CostBasis), fmtGNOT(mark),
				fmtSignedGNOT(mark-p.CostBasis), action))
			return false
		})
	}
	if len(rows) == 0 {
		b.WriteString("No open positions. [Pick a side in the Pit](" + link("") + ").\n\n")
	} else {
		b.WriteString("| Position | Qty | Paid | Worth now | P&L | |\n|---|---|---|---|---|---|\n")
		b.WriteString(strings.Join(rows, "\n") + "\n\n")
		b.WriteString(ufmt.Sprintf("**Open P&L %s GNOT** · delta %s GNOT per point of ALE\n\n", fmtSignedGNOT(markTotal-costTotal), trimFloat4(delta)))
	}
	if owed > 0 {
		b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Claim %s GNOT\" />\n\n", txlink.Call("Claim"), fmtGNOT(owed)))
	}
	st := getStatsRO(who)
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
