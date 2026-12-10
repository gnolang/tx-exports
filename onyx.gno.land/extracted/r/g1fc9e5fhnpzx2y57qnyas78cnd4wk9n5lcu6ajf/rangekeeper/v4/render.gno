package rangekeeper

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangemath"
)

// Render serves the realm's pages on gnoweb.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "position/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "position/"), 10, 64)
		if err != nil {
			return "# Not found\n\nPosition IDs are numbers, like [position/16](" + link("position/16") + ")."
		}
		return renderPosition(id)
	case path == "deposit":
		return renderDeposit()
	case path == "keepers":
		return renderKeepers()
	}
	return "# Not found\n\n[Back to Range Keeper](" + link("") + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Range Keeper\n\n")
	b.WriteString("**Keeps your GnoSwap liquidity earning.** A GnoSwap position earns swap fees and GNS rewards only while the price is inside its range. ")
	b.WriteString("Deposit it here and set your rules. When the price leaves your range and stays out, anyone can move the range back around the price, ")
	b.WriteString("and earns the small tip you chose for doing it. Keepers can only move your range: only you can change the rules or withdraw.\n\n")

	active, outside := 0, 0
	now := time.Now().Unix()
	rows := ""
	guards.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Guard)
		if !g.Active {
			return false
		}
		active++
		st := check(g, now)
		if st.Side != rm.Inside {
			outside++
		}
		// A list, not a table: six columns break apart at phone width.
		rows += ufmt.Sprintf("- [#%d](%s) %s: range %s %s, price %s, %s, %s\n",
			g.ID, link("position/"+strconv.FormatUint(g.ID, 10)),
			poolName(g), fmtRange(g, g.Lower, g.Upper), priceUnit(g), fmtPrice(g, st.Spot),
			shortStatus(st), plural(g.Count, "move", "moves"))
		return false
	})

	b.WriteString(ufmt.Sprintf("**%s** looked after, **%d** out of range right now, **%s** made.\n\n",
		plural(active, "position", "positions"), outside, plural(totalMoves, "move", "moves")))
	if sandboxPath != "" {
		b.WriteString("<gno-button href=\"" + strings.TrimPrefix(sandboxPath, "gno.land") + "\" label=\"Try it in 5 minutes with a demo position\" />\n\n")
	}
	b.WriteString("<gno-columns>\n")
	b.WriteString("### 1. Approve\nLet this realm hold your position NFT: one call on GnoSwap's gnft realm.\n\n<gno-columns-sep>\n\n")
	b.WriteString("### 2. Deposit\nChoose how wide a new range should be, how long to wait, your slippage limit and the keeper tip.\n\n<gno-columns-sep>\n\n")
	b.WriteString("### 3. Keep earning\nWhen the price stays out, a keeper moves your range back. Fees, rewards and anything left over go to you.\n")
	b.WriteString("</gno-columns>\n\n")
	b.WriteString(ufmt.Sprintf("[Deposit a position](%s) · [Run a keeper](%s)\n\n", link("deposit"), link("keepers")))

	b.WriteString("## Positions\n\n")
	if rows == "" {
		b.WriteString("None yet.\n\n")
	} else {
		b.WriteString(rows + "\n")
	}

	b.WriteString("## Latest moves\n\n")
	if len(feed) == 0 {
		b.WriteString("None yet.\n\n")
	}
	for i := len(feed) - 1; i >= 0; i-- {
		item := feed[i]
		g := getGuard(item.ID)
		if g == nil {
			continue
		}
		b.WriteString(ufmt.Sprintf("- %s: [#%d](%s) %s\n", fmtTime(item.Move.Time), item.ID,
			link("position/"+strconv.FormatUint(item.ID, 10)), moveSummary(g, item.Move)))
	}

	b.WriteString("\n## Why it is safe\n\n")
	b.WriteString("- A keeper can only call `Rebalance`, which puts your tokens back into your own position. Nothing else is open to them.\n")
	b.WriteString("- A move needs GnoSwap's oracle to agree that the price stayed outside your range for your whole wait window, and that it sits close to its one-minute average. A keeper cannot push the price inside the same transaction to force a move.\n")
	b.WriteString("- The swap in a move must return at least the oracle price minus your slippage limit, or the whole move is undone.\n")
	b.WriteString("- Between transactions this realm holds only position NFTs. Fees, rewards and leftovers are sent to you in the same transaction.\n")
	b.WriteString("- `Withdraw` returns your NFT at any time, unstaking it first if needed.\n")
	return b.String()
}

func renderPosition(id uint64) string {
	g := getGuard(id)
	if g == nil {
		return ufmt.Sprintf("# Position #%d\n\nThis position is not deposited here. [Deposit one](%s) or [see all](%s).", id, link("deposit"), link(""))
	}
	idStr := strconv.FormatUint(id, 10)
	st := check(g, time.Now().Unix())

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Position #%d\n\n[All positions](%s)\n\n", id, link("")))
	if st.Ready {
		b.WriteString("> [!WARNING]\n> **Out of range and ready to move:** " + st.Reason + ". Anyone can move it now with the button below.\n\n")
	} else if st.Side == rm.Inside {
		b.WriteString("> [!SUCCESS]\n> **" + capitalize(st.Reason) + ".**\n\n")
	} else {
		b.WriteString("> [!NOTE]\n> **" + capitalize(st.Reason) + ".**\n\n")
	}

	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Owner | `" + g.Owner.String() + "` |\n")
	b.WriteString("| Pool | " + poolName(g) + " |\n")
	b.WriteString(ufmt.Sprintf("| Range | %s %s (ticks %d to %d) |\n", fmtRange(g, g.Lower, g.Upper), priceUnit(g), g.Lower, g.Upper))
	b.WriteString(ufmt.Sprintf("| Price now | %s %s (tick %d) |\n", fmtPrice(g, st.Spot), priceUnit(g), st.Spot))
	b.WriteString("| Staked in GnoSwap | " + yesNo(g.Staked) + " |\n")
	b.WriteString("| Deposited | " + fmtTime(g.Since) + " |\n")
	b.WriteString(ufmt.Sprintf("| Moves | %d |\n\n", g.Count))

	b.WriteString("### Rules\n\n")
	b.WriteString(rulesWords(g) + "\n\n")

	if g.Active {
		b.WriteString("### Move it\n\n")
		b.WriteString("Anyone can call this. It only goes through when the rules above allow a move, and the caller earns the tip.\n\n")
		b.WriteString("<gno-form exec=\"Rebalance\">\n")
		b.WriteString("  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n")
		b.WriteString("</gno-form>\n\n")
	}

	b.WriteString("## History\n\n")
	if len(g.Moves) == 0 {
		b.WriteString("No moves yet.\n\n")
	}
	for i := len(g.Moves) - 1; i >= 0; i-- {
		m := g.Moves[i]
		b.WriteString(ufmt.Sprintf("### %s, block %d\n\n", fmtTime(m.Time), m.Height))
		b.WriteString(moveStory(g, m) + "\n\n")
	}

	if g.Active {
		b.WriteString("## Owner controls\n\n")
		b.WriteString("Only `" + g.Owner.String() + "` can use these.\n\n")
		b.WriteString("#### Change the rules\n\n")
		b.WriteString(rulesForm("SetRules", idStr, g.Rules))
		if g.Rules.Paused {
			b.WriteString("#### Let keepers move it again\n\n<gno-form exec=\"Resume\">\n  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n</gno-form>\n\n")
		} else {
			b.WriteString("#### Stop keepers moving it\n\n<gno-form exec=\"Pause\">\n  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n</gno-form>\n\n")
		}
		b.WriteString("#### Withdraw\n\nSends the position NFT back to you, unstaking it first if needed.\n\n")
		b.WriteString("<gno-form exec=\"Withdraw\">\n  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n</gno-form>\n")
	}
	return b.String()
}

func renderDeposit() string {
	var b strings.Builder
	b.WriteString("# Deposit a position\n\n[All positions](" + link("") + ")\n\n")
	b.WriteString("You need a GnoSwap liquidity position: its ID is the number of its NFT. If it is staked, unstake it first with ")
	b.WriteString("[UnStakeToken](/r/gnoswap/staker$help&func=UnStakeToken), then deposit it with restake set to true.\n\n")
	b.WriteString("### 1. Let Range Keeper hold the NFT\n\n")
	b.WriteString("Call `Approve` on gnft with this realm's address, `" + selfAddr.String() + "`, and your position ID as `tid`.\n\n")
	b.WriteString("<gno-button href=\"/r/gnoswap/gnft$help&func=Approve&approved=" + selfAddr.String() + "\" label=\"Open Approve on gnft\" />\n\n")
	b.WriteString("### 2. Deposit it with your rules\n\n")
	b.WriteString(rulesForm("Deposit", "", Rules{SpreadBps: 500, WaitMinutes: 30, SlippageBps: 100, TipBps: 5}))
	b.WriteString("\nWhat the rules mean:\n\n")
	b.WriteString("- **spreadBps**: how far a new range reaches each side of the price, in basis points. 500 is about ±5%. Narrower earns more per token but leaves the range sooner. ")
	b.WriteString("Ranges come in steps of the pool's tick spacing (60 ticks, about 0.6%, in 0.3% pools; 200 ticks, about 2%, in 1% pools), so a narrow spread gets the nearest whole number of steps, at least one.\n")
	b.WriteString("- **waitMinutes**: how long the price must stay outside your range, by GnoSwap's oracle, before a keeper may move it. Longer waits skip short spikes.\n")
	b.WriteString("- **slippageBps**: the most a move may lose against the oracle price. 100 is 1%.\n")
	b.WriteString("- **tipBps**: what a keeper earns for a move, as a share of the position. 5 is 0.05%. No tip is paid when you move it yourself.\n")
	b.WriteString("- **restake**: keep the position staked in GnoSwap's staker for GNS rewards. Note that GnoSwap restarts a position's reward warm-up each time it is staked again.\n\n")
	b.WriteString("### Pools that keep little price history\n\n")
	b.WriteString("A move needs GnoSwap's oracle to show where the price was over your whole wait. A pool that keeps a single observation can only show that when no swap landed in the window, so in a busy pool a move may wait longer than you set. ")
	b.WriteString("Anyone can make a pool keep more history with [IncreaseObservationCardinalityNext](/r/gnoswap/pool$help&func=IncreaseObservationCardinalityNext) on GnoSwap's pool realm; each extra slot costs about 0.09 GNOT of storage, paid once.\n")
	return b.String()
}

func renderKeepers() string {
	var b strings.Builder
	b.WriteString("# Run a keeper\n\n[All positions](" + link("") + ")\n\n")
	ready := Ready()
	if ready == "" {
		b.WriteString("**Ready to move now:** none.\n\n")
	} else {
		b.WriteString("**Ready to move now:** ")
		for i, id := range strings.Split(ready, ",") {
			if i > 0 {
				b.WriteString(", ")
			}
			b.WriteString("[#" + id + "](" + link("position/"+id) + ")")
		}
		b.WriteString("\n\n")
	}
	b.WriteString("A keeper watches for positions that are ready and calls `Rebalance` on them. Each move pays the owner's tip, in the tokens of the position, to whoever made it.\n\n")
	b.WriteString("1. Ask the realm which positions are ready: `Ready()` returns their IDs, comma-separated. `Status(id)` says why one is not.\n")
	b.WriteString("2. Call `Rebalance` for each. A move makes several GnoSwap calls: one used about 0.3 billion gas on Onyx, and a staked position needs more, so allow 0.8 billion:\n\n")
	remote := "<rpc>"
	if runtime.ChainID() == "onyx-1" {
		remote = "https://rpc.onyx.testnets.gno.land:443"
	}
	b.WriteString("```\ngnokey maketx call -pkgpath " + selfPath + " -func Rebalance -args <id> \\\n  -gas-fee 800000ugnot -gas-wanted 800000000 -broadcast \\\n  -chainid " + runtime.ChainID() + " -remote " + remote + " <key>\n```\n\n")
	b.WriteString("If the rules no longer allow a move when your transaction runs, it fails and nothing changes, so two keepers racing cannot both move a position.\n")
	return b.String()
}

func rulesForm(fn, idStr string, r Rules) string {
	var b strings.Builder
	b.WriteString("<gno-form exec=\"" + fn + "\">\n")
	if idStr == "" {
		b.WriteString("  <gno-input name=\"positionId\" type=\"number\" placeholder=\"Your position ID\" />\n")
	} else {
		b.WriteString("  <gno-input name=\"positionId\" type=\"number\" value=\"" + idStr + "\" readonly=\"true\" />\n")
	}
	b.WriteString("  <gno-input name=\"spreadBps\" type=\"number\" value=\"" + strconv.FormatUint(r.SpreadBps, 10) + "\" description=\"How far a new range reaches each side of the price (500 = about ±5%)\" />\n")
	b.WriteString("  <gno-input name=\"waitMinutes\" type=\"number\" value=\"" + strconv.FormatUint(r.WaitMinutes, 10) + "\" description=\"Minutes the price must stay out of range before a move\" />\n")
	b.WriteString("  <gno-input name=\"slippageBps\" type=\"number\" value=\"" + strconv.FormatUint(r.SlippageBps, 10) + "\" description=\"Most a move may lose to slippage (100 = 1%)\" />\n")
	b.WriteString("  <gno-input name=\"tipBps\" type=\"number\" value=\"" + strconv.FormatUint(r.TipBps, 10) + "\" description=\"Keeper tip per move, share of the position (5 = 0.05%)\" />\n")
	b.WriteString("  <gno-select name=\"restake\" value=\"false\" description=\"Keep it staked in GnoSwap's staker (true or false)\"" + selectedIf(!r.Restake) + " />\n")
	b.WriteString("  <gno-select name=\"restake\" value=\"true\"" + selectedIf(r.Restake) + " />\n")
	b.WriteString("</gno-form>\n\n")
	return b.String()
}

func selectedIf(v bool) string {
	if v {
		return " selected=\"true\""
	}
	return ""
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func rulesWords(g *Guard) string {
	r := g.Rules
	s := ufmt.Sprintf("When the price has stayed outside the range for **%d min**, a keeper may move it to a new range about **%s wide** around the price ",
		r.WaitMinutes, widthWords(r.SpreadBps, g.Spacing))
	s += ufmt.Sprintf("(ranges come in steps of this pool's tick spacing, %d ticks, so the price sits within half a step of the middle). ", g.Spacing)
	s += ufmt.Sprintf("The swap may lose at most **%s%%** against GnoSwap's oracle price, and the keeper earns **%s%%** of the position. ",
		bpsPct(r.SlippageBps), bpsPct(r.TipBps))
	if r.Restake {
		s += "The position is kept staked in GnoSwap's staker."
	} else {
		s += "The position is not staked."
	}
	if r.Paused {
		s += " **Moves are paused by the owner.**"
	}
	return s
}

// moveSummary is one line for the home page.
func moveSummary(g *Guard, m *Move) string {
	s := ufmt.Sprintf("moved to %s %s after the price went %s its range", fmtRange(g, m.NewLower, m.NewUpper), priceUnit(g), sideWords(m.Side))
	if tip := tipWords(g, m); tip != "" {
		s += " (keeper `" + shortAddr(m.Keeper) + "` earned " + tip + ")"
	}
	return s
}

// moveStory explains one move in full.
func moveStory(g *Guard, m *Move) string {
	s := ufmt.Sprintf("The price went **%s** the range %s (tick %d; its %d-min average was tick %d). ",
		sideWords(m.Side), fmtRange(g, m.OldLower, m.OldUpper), m.Spot, g.Rules.WaitMinutes, m.Average)
	switch {
	case m.Rewards != "":
		s += "Unstaked it from GnoSwap's staker and sent " + m.Rewards + " of staking rewards to the owner. "
	case m.Unstaked:
		s += "Unstaked it from GnoSwap's staker (no rewards were due). "
	}
	s += "Took out " + pair(g, m.Out0, m.Out1)
	if m.Fee0 > 0 || m.Fee1 > 0 {
		s += " plus " + pair(g, m.Fee0, m.Fee1) + " in fees"
	}
	s += ". "
	if tip := tipWords(g, m); tip != "" {
		s += "Keeper `" + shortAddr(m.Keeper) + "` earned " + tip + ". "
	} else {
		s += "Moved by `" + shortAddr(m.Keeper) + "`. "
	}
	if m.Sold > 0 {
		sold, bought := g.Token1, g.Token0
		if m.Sell0 {
			sold, bought = g.Token0, g.Token1
		}
		s += "Sold " + fmtAmount(sold, m.Sold) + " for " + fmtAmount(bought, m.Bought) +
			" (at least " + fmtAmount(bought, m.Floor) + " was required). "
	}
	s += ufmt.Sprintf("Put %s into the new range **%s** %s. ", pair(g, m.In0, m.In1), fmtRange(g, m.NewLower, m.NewUpper), priceUnit(g))
	if m.Back0 > 0 || m.Back1 > 0 {
		s += "Sent " + pair(g, m.Back0, m.Back1) + " that did not fit back to the owner. "
	}
	if m.Restaked {
		s += "Staked it again."
	}
	return strings.TrimSpace(s)
}

func tipWords(g *Guard, m *Move) string {
	if m.Tip0 == 0 && m.Tip1 == 0 {
		return ""
	}
	return pair(g, m.Tip0, m.Tip1)
}

// pair prints two token amounts, skipping a zero one.
func pair(g *Guard, a0, a1 int64) string {
	switch {
	case a0 > 0 && a1 > 0:
		return fmtAmount(g.Token0, a0) + " and " + fmtAmount(g.Token1, a1)
	case a1 > 0:
		return fmtAmount(g.Token1, a1)
	case a0 > 0:
		return fmtAmount(g.Token0, a0)
	}
	return "nothing"
}

func shortStatus(st status) string {
	switch {
	case st.Side == rm.Inside:
		return "in range"
	case st.Ready:
		return "**ready to move**"
	}
	return "out of range, waiting"
}

func poolName(g *Guard) string {
	return symbol(g.Token0) + "/" + symbol(g.Token1) + " " + feeWords(g.Fee)
}

func feeWords(fee uint32) string {
	switch fee {
	case 100:
		return "0.01%"
	case 500:
		return "0.05%"
	case 3000:
		return "0.3%"
	case 10000:
		return "1%"
	}
	return strconv.FormatUint(uint64(fee), 10) + " ppm"
}

func bpsPct(bps uint64) string {
	whole := bps / 100
	frac := bps % 100
	if frac == 0 {
		return strconv.FormatUint(whole, 10)
	}
	f := strconv.FormatUint(frac, 10)
	if frac < 10 {
		f = "0" + f
	}
	return strconv.FormatUint(whole, 10) + "." + strings.TrimRight(f, "0")
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

func capitalize(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

// link returns a gnoweb link to one of this realm's pages.
func link(page string) string {
	base := strings.TrimPrefix(selfPath, "gno.land")
	if page == "" {
		return base
	}
	return base + ":" + page
}
