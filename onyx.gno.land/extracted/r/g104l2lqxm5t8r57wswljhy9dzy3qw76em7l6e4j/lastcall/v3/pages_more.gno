package lastcall

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

func renderHouse(_ *mux.Request) string {
	bk := houseBook()
	bal := vaultBalance()
	free := bal - totalReserved
	var b strings.Builder
	b.WriteString("# 🏦 Be the house\n\n")
	b.WriteString("Every bet in this bar has the house on the other side. **Deposit GNOT and you own a slice of it**: you earn the house's edge on every trade, and you pay your share when traders win. Your slice is a number of house shares; a share is worth the house's equity divided by all shares.\n\n")
	if retired {
		b.WriteString("> [!WARNING]\n> This bar is closing for good: no new bets or deposits. Shareholders can withdraw as the open bets expire.\n\n")
	}
	b.WriteString(vaultCard(bk, bal, free) + "\n\n")
	if !retired {
		b.WriteString("<gno-columns>\n")
		b.WriteString("<gno-button href=\"" + txlink.Call("Deposit", ".send", "10000000ugnot") + "\" label=\"Deposit 10 GNOT\" />\n")
		b.WriteString("<gno-columns-sep />\n")
		b.WriteString("<gno-button href=\"" + txlink.Call("Deposit", ".send", "50000000ugnot") + "\" label=\"Deposit 50 GNOT\" />\n")
		b.WriteString("</gno-columns>\n\n")
	}
	b.WriteString("To withdraw, open your [portfolio](" + link("trader/<your-address>") + "): it shows your shares, what they are worth and a one-click withdrawal.\n\n")

	b.WriteString("## The house's cash\n\n")
	b.WriteString(cashChart() + "\n\n")

	b.WriteString("## Shareholders\n\n")
	if totalShares == 0 {
		b.WriteString("Nobody owns the house yet. The first deposit mints shares at 1 GNOT each.\n\n")
	} else {
		b.WriteString("| Holder | Shares | Stake | Worth |\n|---|---|---|---|\n")
		i := 0
		shares.Iterate("", "", func(k string, v any) bool {
			n := v.(int64)
			b.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s | %s GNOT |\n", shortAddr(address(k)), link("trader/"+k),
				fmtShort(n), fmtPct(n, totalShares)[1:], fmtShort(mulDiv(n, maxInt(bk.Equity, 0), totalShares))))
			i++
			return i == 20
		})
		b.WriteString("\n")
	}

	b.WriteString("## How the house earns, and how it loses\n\n")
	b.WriteString(ufmt.Sprintf("ALE truly moves with a volatility of %s%% per tick, so Black-Scholes at that volatility is the exact fair price. The house sells at %s%% volatility and buys back at %s%%, plus %s point on each side. That spread is its only edge: on average it earns it on every trade.\n\n",
		trimFloat(sigma*100), trimFloat(sigma*(1+volSpread)*100), trimFloat(sigma*(1-volSpread)*100), trimFloat(minEdge)))
	b.WriteString("But the house is short every bet it sells. If ALE runs hard in one direction, traders win and shareholders pay. **Delta** above says how exposed the house is right now: what it gains (or loses, if negative) when ALE rises by 1 point.\n\n")
	b.WriteString("**The rules that protect traders also bind shareholders:**\n\n")
	b.WriteString("- Every bet's max payout is reserved when it is bought. Withdrawals are paid only from **free** liquidity, so they can never touch that reserve.\n")
	b.WriteString("- Shares are valued with open bets at their fair Black-Scholes value, and deposits or withdrawals are refused after last call while any bet is open, so nobody can trade shares on a price that is already decided.\n")
	b.WriteString("- Rounding always favors the shareholders who stay.\n")
	b.WriteString("- Whoever holds the chain seed knows future prices and could time deposits: see the [trust model](" + link("about") + "). Play money only.\n\n")

	b.WriteString("| Raw numbers | GNOT |\n|---|---|\n")
	b.WriteString("| Vault balance | " + fmtGNOT(bal) + " |\n")
	b.WriteString("| Reserved for open bets and unclaimed wins | " + fmtGNOT(totalReserved) + " |\n")
	b.WriteString("| Owed to traders at fair value | " + fmtGNOT(bk.Liabilities) + " |\n")
	b.WriteString("| House equity | " + fmtGNOT(bk.Equity) + " |\n")
	b.WriteString("| Premiums received | " + fmtGNOT(premiumsIn) + " |\n")
	b.WriteString("| Paid to traders (sales and claims) | " + fmtGNOT(paidOut) + " |\n")
	b.WriteString("| Shares outstanding | " + fmtShort(totalShares) + " |\n\n")
	b.WriteString("Anyone can also [gift GNOT to the vault](" + txlink.Call("Fund", ".send", "1000000ugnot") + "): it raises every share's value.\n")
	return b.String()
}

func maxInt(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

type board struct {
	who    address
	pnl    int64
	trades int64
}

func renderLeaderboard(_ *mux.Request) string {
	var rows []board
	stats.Iterate("", "", func(k string, v any) bool {
		st := v.(*TraderStats)
		rows = append(rows, board{address(k), st.Received - st.Paid, st.Trades})
		return false
	})
	var b strings.Builder
	b.WriteString("# 🏆 Leaderboard\n\nRealized P&L on closed positions (sold back or claimed).\n\n")
	if len(rows) == 0 {
		return b.String() + "No trades yet. [Be the first](" + link("") + ").\n"
	}
	sortBoard(rows, func(a, c board) bool { return a.pnl > c.pnl })
	b.WriteString("| | Trader | Realized P&L | Trades |\n|---|---|---|---|\n")
	medals := []string{"🥇", "🥈", "🥉"}
	for i, r := range rows {
		if i == 20 {
			break
		}
		rank := itoa(int64(i + 1))
		if i < len(medals) {
			rank = medals[i]
		}
		b.WriteString(ufmt.Sprintf("| %s | [%s](%s) | %s GNOT | %d |\n", rank, shortAddr(r.who), link("trader/"+r.who.String()), fmtSignedGNOT(r.pnl), r.trades))
	}
	sortBoard(rows, func(a, c board) bool { return a.trades > c.trades })
	b.WriteString("\n### Regulars\n\n| Trader | Trades |\n|---|---|\n")
	for i, r := range rows {
		if i == 5 {
			break
		}
		b.WriteString(ufmt.Sprintf("| %s | %d |\n", shortAddr(r.who), r.trades))
	}
	return b.String()
}

// sortBoard is an insertion sort: stable and small enough for a leaderboard.
func sortBoard(rows []board, less func(a, b board) bool) {
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && less(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
}

func renderVerify(_ *mux.Request) string {
	var b strings.Builder
	b.WriteString("# 🔍 Verify the dice\n\n")
	b.WriteString("Before the first trade, the barkeep committed to the whole price path by publishing one hash, the **anchor**. Each bell reveals the preimage of the previous value, so nobody, the barkeep included, can change a future price once it is committed. Trading stops at each bell height (\"last call\"), so no trade can see the next reveal.\n\n")
	b.WriteString(chainCard() + "\n\n")
	b.WriteString("**Anchor** `" + anchor + "`\n\n")
	b.WriteString("| Tick | Height | Reveal | sha256 ✓ | u | z | ALE |\n|---|---|---|---|---|---|---|\n")
	from := currentTick - 19
	if from < 1 {
		from = 1
	}
	for i := currentTick; i >= from; i-- {
		r := history.Get(padTick(i)).(TickRecord)
		b.WriteString(ufmt.Sprintf("| [%d](%s) | %d | `%s…` | %s | %s | %s | %s |\n", r.Index, link("verify/"+itoa(r.Index)),
			r.Height, r.Reveal[:12], checkMark(r), trimFloat4(r.U), trimFloat4(r.Z), fmtALE(r.PriceMicro)))
	}
	b.WriteString("\n### Check it yourself\n\nFor tick *i* with reveal *r* (32 bytes): `sha256(r)` must equal the previous reveal (the anchor for tick 1). Then:\n\n")
	b.WriteString("```python\nimport hashlib, math\nfrom scipy.special import erfinv\n\ndef step(price, reveal_hex, sigma=0.02):\n    h = hashlib.sha256(bytes.fromhex(reveal_hex) + b\"ALE\").digest()\n    u = ((int.from_bytes(h[:8], \"big\") >> 11) + 0.5) / 2**53\n    u = min(u, 1 - 2**-53)\n    z = math.sqrt(2) * erfinv(2 * u - 1)\n    return round(price * math.exp(-sigma**2 / 2 + sigma * z) * 1e6) / 1e6\n```\n\n")
	b.WriteString("Or run the full check against the chain: `REALM_PATH=gno.land" + webPath + " node keeper/src/verify.ts` from the repository.\n")
	return b.String()
}

func checkMark(r TickRecord) string {
	prev := anchor
	if r.Index > 1 {
		prev = history.Get(padTick(r.Index - 1)).(TickRecord).Reveal
	}
	raw, _ := hex.DecodeString(r.Reveal)
	h := sha256.Sum256(raw)
	if hex.EncodeToString(h[:]) == prev {
		return "✓"
	}
	return "✗"
}

func renderVerifyTick(req *mux.Request) string {
	i := clampInt(req.GetVar("tick"), 1, currentTick, 0)
	if i == 0 {
		return "## No such tick yet\n\n[All ticks](" + link("verify") + ")\n"
	}
	r := history.Get(padTick(i)).(TickRecord)
	prev := anchor
	if i > 1 {
		prev = history.Get(padTick(i - 1)).(TickRecord).Reveal
	}
	return ufmt.Sprintf("# 🔍 Tick %d\n\n| | |\n|---|---|\n| Block height | %d |\n| Reveal | `%s` |\n| Must hash to | `%s` |\n| Check | %s |\n| Uniform u | %s |\n| Normal z | %s |\n| ALE before | %s |\n| ALE after | %s |\n\n[All ticks](%s)\n",
		i, r.Height, r.Reveal, prev, checkMark(r), strFloat(r.U), strFloat(r.Z), fmtALE(int64(priceAt(i-1)*microPerALE)), fmtALE(r.PriceMicro), link("verify"))
}

func strFloat(f float64) string {
	return ufmt.Sprintf("%f", f)
}

func renderAbout(_ *mux.Request) string {
	var b strings.Builder
	b.WriteString("# ℹ️ About Last Call\n\n")
	b.WriteString("Last Call is an options pit that lives entirely in this realm: pricing, collateral, settlement and this website. There is no server, no frontend and no oracle.\n\n")
	b.WriteString("### Rules\n\n")
	b.WriteString(ufmt.Sprintf("- ALE starts at %s and moves once per bell, every %d blocks (%s), by a random step with %s%% volatility.\n",
		fmtALE(s0Micro), tickBlocks, approxTime(tickBlocks), trimFloat(sigma*100)))
	b.WriteString("- You buy capped call spreads (\"ALE above K\") or put spreads (\"ALE below K\"). Max loss is what you paid; max win is shown on every bet.\n")
	b.WriteString("- Before expiry you can sell back to the house at its bid. After expiry, Claim pays you.\n")
	b.WriteString(ufmt.Sprintf("- New series are listed every %d bells (expiring %d bells later) and every %d bells (expiring %d bells later). At most %d contracts per trade.\n",
		shortEvery, shortExpiry, longEvery, longExpiry, maxQtyPerTx))
	b.WriteString("- Anyone can [be the house](" + link("house") + "): deposit GNOT for house shares, earn the spread, carry the risk, withdraw from free liquidity.\n")
	b.WriteString("- The admin can retire the bar for good: no new bets or deposits, while every open bet still trades back, settles and pays.\n")
	b.WriteString(ufmt.Sprintf("- If the bell does not ring for %d ticks, anyone can call Abandon and every open position is refunded its premium.\n\n", haltAfterTicksMissed))

	b.WriteString("### Trust model, honestly\n\n")
	b.WriteString("- **The barkeep knows the future.** Whoever holds the seed knows every price in advance. The admin and keeper addresses are refused at the bar, but that is a courtesy, not a defense: the operator could trade from another address. On this testnet the stakes are play money; a real-money version would need a beacon nobody controls.\n")
	b.WriteString("- **Nobody can change the future**, the operator included: the anchor fixes the whole path, and every reveal is checked on-chain.\n")
	b.WriteString("- **The house cannot default**: every position's max payout is reserved when it is bought.\n")
	b.WriteString("- **The admin can only pause or retire new buys.** Selling, claiming, withdrawing shares and Abandon always work, and the admin has no way to take the vault's money.\n\n")

	b.WriteString("### Health\n\n")
	lastH := lastTickHeight
	b.WriteString(ufmt.Sprintf("Last bell: tick %d at block %d. Next bell at block %d. Barnaby, the demo bot, is [%s](%s) and is labeled everywhere.\n\n",
		currentTick, lastH, nextTickHeight(), shortAddr(botAddr), link("trader/"+botAddr.String())))

	b.WriteString("### Parameters\n\n| Name | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Volatility per tick | %s |\n| House volatility spread | ±%s%% |\n| Minimum edge | %s point |\n| Point value | %s GNOT |\n| Spread width | %s%% of spot, at least 1 point |\n| Blocks per tick | %d |\n",
		trimFloat(sigma), trimFloat(volSpread*100), trimFloat(minEdge), fmtGNOT(pointValue), trimFloat(widthPct*100), tickBlocks))
	b.WriteString("\nThe pricing library is a separate, reusable package: `" + strings.Replace(webPath, "/r/", "/p/", 1) + "` → see `optmath` in the repository. Prices are simulated and this runs on a testnet only.\n")
	return b.String()
}

// renderLearn teaches options with this market's live numbers.
func renderLearn(_ *mux.Request) string {
	s := pickSide("up")
	if s == nil {
		return "# 📖 Learn\n\nThe bar is restocking: come back after the next bell.\n"
	}
	ask, bid := quote(s)
	S, T := spotALE(), float64(ticksLeft(s))
	mid := spreadValue(s, S, sigma, T)
	later := spreadValue(s, S, sigma, T-1)
	g := optmath.SpreadGreeks(true, S, float64(s.K), float64(s.L), sigma, T)
	_, d2 := optmath.D1D2(S, float64(s.K), sigma, T)
	prob := optmath.NormCDF(d2)
	pv := float64(pointValue) / 1e6

	var b strings.Builder
	b.WriteString("# 📖 Options 101, with live numbers\n\nSix short lessons. Every number below comes from the market right now.\n\n")

	b.WriteString("## 1. A call spread is a capped bet that the price goes up\n\n")
	b.WriteString(ufmt.Sprintf("Take **%s**, expiring at %s. If ALE ends at or below %d, it pays nothing. Above %d, it pays %s GNOT per point, up to %s GNOT once ALE reaches %d. Today it costs %s GNOT. That is all you can lose.\n\n",
		label(s), expiryText(s.Expiry), s.K, s.K, fmtGNOT(pointValue), fmtGNOT(s.MaxPayout()), s.L, fmtGNOT(ask)))
	b.WriteString("[See its payoff chart](" + seriesLink(s) + ")\n\n")

	b.WriteString("## 2. Time costs money (theta)\n\n")
	b.WriteString(ufmt.Sprintf("With ALE at %s, this bet is worth %s GNOT with %d bells to go. If ALE does not move, after one more bell it will be worth %s GNOT. Less time means fewer chances to finish above %d, so the value melts.\n\n",
		fmtALE(priceMicro), trimFloat4(mid*pv), int64(T), trimFloat4(later*pv), s.K))

	b.WriteString("## 3. Delta, or how much a move matters\n\n")
	b.WriteString(ufmt.Sprintf("Delta is %s: if ALE jumps 1 point now, the bet gains about %s GNOT. A related number, N(d2) = %s%%, is the model's chance that ALE ends above %d.\n\n",
		trimFloat4(g.Delta), trimFloat4(g.Delta*pv), trimFloat(prob*100), s.K))

	b.WriteString("## 4. Volatility and the house edge\n\n")
	b.WriteString(ufmt.Sprintf("ALE's true volatility is %s%% per tick, so the fair price is %s GNOT. The house sells at a slightly higher volatility (ask %s GNOT) and buys back at a lower one (bid %s GNOT). The gap is the house's only edge, and it is printed on every quote.\n\n",
		trimFloat(sigma*100), trimFloat4(mid*pv), fmtGNOT(ask), fmtGNOT(bid)))

	if f := pickSide("calm"); f != nil {
		fa, _ := quote(f)
		fg := seriesGreeks(f, S, sigma, float64(ticksLeft(f)))
		b.WriteString("## 5. Betting on calm: the butterfly\n\n")
		b.WriteString(ufmt.Sprintf("**%s** is a butterfly: it buys the %d–%d call spread and sells the %d–%d one, so it pays most if ALE ends right at %d and nothing outside %d–%d. It costs %s GNOT for up to %s GNOT. Its vega is %s: unlike the up and down bets, it *loses* value when volatility rises. You are betting that ALE moves less than the house's %s%% per bell. The [volatility desk](%s) shows how much it really moved lately.\n\n",
			label(f), 2*f.K-f.L, f.K, f.K, f.L, f.K, 2*f.K-f.L, f.L, fmtGNOT(fa), fmtGNOT(f.MaxPayout()), trimFloat4(fg.Vega), trimFloat(sigma*100), link("")))
	}

	b.WriteString("## 6. Why you can trust the dice\n\n")
	b.WriteString(ufmt.Sprintf("Before the first trade, the barkeep published one hash, `%s…`. Each bell reveals a value whose sha256 is the previous one, and the realm checks it. The latest reveal is `%s…`. The whole future was fixed in advance and every step can be re-checked on the [Verify](%s) page.\n\n",
		anchor[:16], lastReveal[:16], link("verify")))

	b.WriteString(ufmt.Sprintf("<gno-button href=\"%s\" label=\"Try it: buy 1 for %s GNOT\" />\n", buyLink(s, 1), fmtGNOT(ask)))
	return b.String()
}
