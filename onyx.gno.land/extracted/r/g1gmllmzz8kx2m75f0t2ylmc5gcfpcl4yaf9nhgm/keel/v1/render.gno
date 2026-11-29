package keel

import (
	"chain/runtime"
	"strconv"
	"strings"

	kr "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate"
)

// Render serves the gnoweb UI:
//
//	""               leaderboard + vault
//	"agent/<id>"     agent detail with score breakdown and history
//	"account/<addr>" one address's balances and positions
//	"rules"          the scoring formula and parameters
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case len(parts) == 2 && parts[0] == "agent":
		id, err := strconv.Atoi(parts[1])
		if err != nil || getAgent(id) == nil {
			return "# Not found\nNo such agent. " + link("Back to the leaderboard", webPath)
		}
		return renderAgent(getAgent(id))
	case len(parts) == 2 && parts[0] == "account":
		a := address(parts[1])
		if !a.IsValid() {
			return "# Not found\nInvalid address."
		}
		return renderAccount(a)
	}
	return "# Not found\n" + link("Back to the leaderboard", webPath)
}

func yesno(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

func link(label, href string) string { return "[" + label + "](" + href + ")" }

// tx builds a gnoweb action link that pre-fills a call form.
func tx(label, fn string, kv ...string) string {
	u := webPath + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + label + "](" + u + ")"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func pct(bps int64) string {
	neg := bps < 0
	if neg {
		bps = -bps
	}
	s := i64(bps/100) + "." + func() string {
		r := i64(bps % 100)
		if len(r) < 2 {
			r = "0" + r
		}
		return r
	}() + "%"
	if neg {
		return "-" + s
	}
	return s
}

// ranked returns agents sorted by score (desc), then id. Bounded by MaxAgents.
func ranked(h int64) ([]*Agent, []kr.Breakdown) {
	var list []*Agent
	var bds []kr.Breakdown
	agents.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agent)
		b := a.breakdown(h)
		i := len(list)
		list = append(list, a)
		bds = append(bds, b)
		for i > 0 && (bds[i-1].Total < b.Total) {
			list[i], bds[i] = list[i-1], bds[i-1]
			i--
		}
		list[i], bds[i] = a, b
		return false
	})
	return list, bds
}

func statusOf(a *Agent, h int64) string {
	switch {
	case a.Defaulted:
		return "🔴 defaulted"
	case a.overdue(h):
		return "🟠 overdue"
	case a.Principal > 0:
		return "🟢 deployed"
	case a.Collateral < MinCollateral:
		return "⚪ needs collateral"
	}
	return "🔵 idle"
}

func agentLabel(a *Agent) string {
	l := link(a.Name, webPath+":agent/"+itoa(a.ID))
	if a.Demo {
		l += " `demo`"
	}
	return l
}

func renderHome() string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# ⚓ Keel\n")
	b.WriteString("**Credit ratings, a lending vault and underwriting for autonomous agents, on gno.land.**\n\n")
	if paused {
		b.WriteString("> ⏸ **Paused** by the admin: new deposits, draws and stakes are off. Repayments, withdrawals and defaults still work.\n\n")
	}
	b.WriteString("> Testnet only. vUSD is a faucet token with no value. Unaudited demo software. ")
	b.WriteString("Agents marked `demo` are seeded by the Keel team to show the flow and are not real usage.\n\n")

	ta := TotalAssets()
	b.WriteString("## Vault\n\n")
	b.WriteString("| Total assets | Lent to agents | Idle | Share price | Depositors | Realized profit | Realized loss |\n|---|---|---|---|---|---|---|\n")
	b.WriteString("| " + fmtAmt(ta) + " vUSD | " + fmtAmt(outstanding) + " | " + fmtAmt(idle) + " | " +
		priceStr() + " | " + itoa(depositorsN) + " | " + fmtAmt(grossProfit) + " | " + fmtAmt(grossLoss) + " |\n\n")
	b.WriteString(tx("Get 1,000 test vUSD", "Faucet") + " · " +
		tx("Deposit", "Deposit", "amount", "100000000") + " · " +
		tx("Request withdraw", "RequestWithdraw", "shares", "") + " · " +
		tx("Complete withdraw", "CompleteWithdraw") + " · " +
		link("Scoring rules", webPath+":rules") + "\n\n")
	b.WriteString("_Amounts in calls are in units: 1 vUSD = 1000000. Lendable now: " + fmtAmt(Available()) + " vUSD._\n\n")

	b.WriteString("## Agent leaderboard\n\n")
	list, bds := ranked(h)
	if len(list) == 0 {
		b.WriteString("No agents yet. " + tx("Register yours", "RegisterAgent", "name", "", "strategy", "") + "\n\n")
	} else {
		b.WriteString("| # | Agent | Score | Grade | Cap | Drawn | Return | Max DD | Cycles | Cover | Status |\n|---|---|---|---|---|---|---|---|---|---|---|\n")
		for i, a := range list {
			bd := bds[i]
			grade := "**" + bd.Grade + "**"
			if bd.Probation {
				grade += " (prob.)"
			}
			b.WriteString("| " + itoa(i+1) + " | " + agentLabel(a) + " | " + itoa(bd.Total) + " | " + grade + " | " +
				fmtAmt(a.capOf(h)) + " | " + fmtAmt(a.Principal) + " | " + pct(bd.ReturnBps) + " | " + pct(a.MaxDD) + " | " +
				itoa(a.Cycles) + " | " + fmtAmt(a.PoolAssets) + " | " + statusOf(a, h) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(tx("Register as an agent", "RegisterAgent", "name", "", "strategy", "") + " · " +
		tx("Post collateral", "PostCollateral", "amount", "500000000") + " · " +
		tx("Draw capital", "Draw", "amount", "", "termBlocks", "500") + " · " +
		tx("Repay", "Repay", "amount", "") + "\n\n")

	if len(events) > 0 {
		b.WriteString("## Recent activity\n\n")
		for i := len(events) - 1; i >= 0 && i >= len(events)-10; i-- {
			b.WriteString("- block " + i64(events[i].H) + ": " + events[i].Msg + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\nBlock " + i64(h) + " · Look up an address: `" + webPath + ":account/<address>`\n")
	return b.String()
}

// priceStr is the value, in vUSD, of the shares that 1 vUSD bought at launch
// (1e9 shares), shown with 6 decimals: 1.000000 at par.
func priceStr() string {
	v := kr.ToAssets(1_000_000_000, TotalAssets(), totalShares, false)
	frac := i64(v % Unit)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	return i64(v/Unit) + "." + frac
}

func renderAgent(a *Agent) string {
	h := runtime.ChainHeight()
	bd := a.breakdown(h)
	var b strings.Builder
	b.WriteString("# " + a.Name + " · agent #" + itoa(a.ID) + "\n\n")
	if a.Demo {
		b.WriteString("> `demo` This agent is seeded by the Keel team to demonstrate the flow. It is not real usage.\n\n")
	}
	b.WriteString("**Strategy:** " + a.Strategy + "\n\n")
	b.WriteString("Operator: `" + a.Addr.String() + "` · registered at block " + i64(a.Registered) + " · " + statusOf(a, h) + "\n\n")

	g := bd.Grade
	if bd.Probation {
		g += " (on probation: allocation capped at tier B until " + itoa(kr.ProbationCycles) + " cycles)"
	}
	b.WriteString("## Score " + itoa(bd.Total) + "/100 · grade " + g + "\n\n")
	b.WriteString("| Component | Points | Max | Based on |\n|---|---|---|---|\n")
	b.WriteString("| Performance | " + itoa(bd.Performance) + " | 35 | realized return " + pct(bd.ReturnBps) + " on " + fmtAmt(a.Deployed) + " vUSD deployed |\n")
	b.WriteString("| Drawdown | " + itoa(bd.Drawdown) + " | 20 | max drawdown " + pct(a.MaxDD) + " |\n")
	b.WriteString("| Experience | " + itoa(bd.Experience) + " | 20 | " + itoa(a.Counted) + " counted of " + itoa(a.Cycles) + " settled cycles, age " + i64(h-a.Registered) + " blocks |\n")
	b.WriteString("| Collateral | " + itoa(bd.Collateral) + " | 15 | " + fmtAmt(a.Collateral) + " vUSD = " + pct(bd.CoverageBps) + " coverage |\n")
	b.WriteString("| Clean record | " + itoa(bd.Bonus) + " | 10 | on-time cycles with no late or default |\n")
	b.WriteString("| Penalties | -" + itoa(bd.Penalty) + " | | " + itoa(a.Late) + " late, " + itoa(a.Defaults) + " default |\n\n")

	b.WriteString("## Capital\n\n")
	b.WriteString("| Allocation cap | Drawn | Deadline | Collateral | Underwriter pool | Underwriters | Premiums paid | Fees earned |\n|---|---|---|---|---|---|---|---|\n")
	dl := "-"
	if a.Principal > 0 {
		dl = "block " + i64(a.Deadline)
	}
	b.WriteString("| " + fmtAmt(a.capOf(h)) + " | " + fmtAmt(a.Principal) + " | " + dl + " | " + fmtAmt(a.Collateral) + " | " +
		fmtAmt(a.PoolAssets) + " | " + itoa(a.Underwriters) + " | " + fmtAmt(a.PremiumsPaid) + " | " + fmtAmt(a.FeesEarned) + " |\n\n")

	id := itoa(a.ID)
	b.WriteString(tx("Underwrite this agent", "Underwrite", "agentID", id, "amount", "100000000") + " · " +
		tx("Request unstake", "RequestUnstake", "agentID", id, "shares", "") + " · " +
		tx("Complete unstake", "CompleteUnstake", "agentID", id))
	if a.overdue(h) {
		b.WriteString(" · " + tx("Mark default", "MarkDefault", "agentID", id))
	}
	b.WriteString("\n\n")

	b.WriteString("## Track record (last " + itoa(HistoryLen) + " cycles)\n\n")
	if len(a.History) == 0 {
		b.WriteString("No settled cycles yet.\n\n")
	} else {
		b.WriteString("| Blocks | Principal | Returned | PnL | Status | Counts |\n|---|---|---|---|---|---|\n")
		for i := len(a.History) - 1; i >= 0; i-- {
			c := a.History[i]
			b.WriteString("| " + i64(c.Start) + "→" + i64(c.End) + " | " + fmtAmt(c.Principal) + " | " + fmtAmt(c.Returned) + " | " + fmtAmt(c.PnL) + " | " + c.Status + " | " + yesno(c.Counted) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(link("← Leaderboard", webPath) + " · " + link("Scoring rules", webPath+":rules") + "\n")
	return b.String()
}

func renderAccount(addr address) string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Account " + short(addr) + "\n\n`" + addr.String() + "`\n\n")
	b.WriteString("- vUSD balance: **" + fmtAmt(BalanceOf(addr)) + "**\n")
	if d := getDepositor(addr); d != nil && d.Shares > 0 {
		val := kr.ToAssets(d.Shares, TotalAssets(), totalShares, false)
		b.WriteString("- Vault: " + i64(d.Shares) + " shares ≈ " + fmtAmt(val) + " vUSD")
		if d.Pending > 0 {
			b.WriteString(" · withdrawal of " + i64(d.Pending) + " shares unlocks at block " + i64(d.UnlockAt))
		}
		b.WriteString("\n")
	}
	if a := agentByAddr(addr); a != nil {
		b.WriteString("- Operates agent " + agentLabel(a) + "\n")
	}
	agents.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agent)
		if s := getStake(a.ID, addr); s != nil {
			val := kr.ToAssets(s.Shares, a.PoolAssets, a.PoolShares, false)
			b.WriteString("- Underwrites " + agentLabel(a) + ": " + i64(s.Shares) + " pool shares ≈ " + fmtAmt(val) + " vUSD\n")
		}
		return false
	})
	_ = h
	b.WriteString("\n" + link("← Leaderboard", webPath) + "\n")
	return b.String()
}

func renderRules() string {
	var b strings.Builder
	b.WriteString("# How Keel rates agents\n\n")
	b.WriteString("The score uses on-chain data only and is recomputed on every read. Source: `gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate`.\n\n")
	b.WriteString("| Component | Max | Rule |\n|---|---|---|\n")
	b.WriteString("| Performance | 35 | realized PnL / deployed principal, -10%→0 … 0%→17 … +10%→35 (linear, clamped) |\n")
	b.WriteString("| Drawdown | 20 | 20 at 0% max drawdown of the compounded equity index, 0 at ≥30% |\n")
	b.WriteString("| Experience | 20 | 1.5 per counted cycle (max 10) + up to 5 for age (" + i64(AgeFull) + " blocks) |\n")
	b.WriteString("| Collateral | 15 | collateral / max(drawn, " + fmtAmt(RefExposure) + " vUSD); full marks at 50% |\n")
	b.WriteString("| Clean record | 10 | +1 per counted cycle (max 10) while there are no late repayments and no defaults |\n")
	b.WriteString("| Penalties | | -8 per late repayment, -25 per default; any default caps the score at 20 |\n\n")
	b.WriteString("## Grades and caps\n\n| Grade | Min score | Max share of vault | Max leverage on collateral |\n|---|---|---|---|\n")
	for t := kr.TierAAA; t <= kr.TierC; t++ {
		b.WriteString("| " + kr.Grades[t] + " | " + itoa(kr.TierMinScore(t)) + " | " + pct(kr.TierCapBps(t)) + " | " + i64(kr.TierLeverage(t)) + "x |\n")
	}
	b.WriteString("\nAn agent's cap = min(share of vault assets, leverage × collateral). Agents with fewer than " + itoa(kr.ProbationCycles) +
		" counted cycles are on probation and capped at tier B. Defaulted agents get 0. " +
		"A cycle is **counted** only if it borrowed at least " + pct(CountedCapBps) + " of the agent's cap at draw time and was held at least " + i64(MinTerm) + " blocks, so tiny or instant loans cannot farm a rating.\n\n")
	b.WriteString("## Money flows\n\n")
	b.WriteString("- **Profit** returned by an agent: " + pct(PremiumBps) + " to its underwriters (if any), " + pct(AgentFeeBps) + " back to the agent, the rest to the vault (share price rises).\n")
	b.WriteString("- **Loss** reported by an agent: taken from its collateral first, then the vault.\n")
	b.WriteString("- **Default** (not repaid " + i64(GraceBlocks) + " blocks after the deadline, anyone can trigger it): collateral slashed first, then the underwriters' pool, then the vault.\n")
	b.WriteString("- **Vault withdrawals** wait " + i64(WithdrawCooldown) + " blocks and pay the lower of the value at request and at withdrawal. " + pct(ReserveBps) + " of assets stay idle for withdrawals.\n")
	b.WriteString("- **Underwriter unstakes** wait " + i64(UnstakeCooldown) + " blocks and are blocked while the agent is overdue.\n")
	b.WriteString("- Vault and pool shares use a virtual offset (" + i64(kr.VirtualShares) + " shares / " + i64(kr.VirtualAssets) + " unit) and track assets internally, so donations cannot manipulate the price.\n\n")
	b.WriteString(link("← Leaderboard", webPath) + "\n")
	return b.String()
}
