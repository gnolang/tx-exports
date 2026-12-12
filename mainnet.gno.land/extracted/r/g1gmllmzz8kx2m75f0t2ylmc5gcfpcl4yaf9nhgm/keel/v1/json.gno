package keel

import (
	"chain/runtime"
	"strconv"
	"strings"

	kr "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate"
)

// JSON views for the web client, read with vm/qeval. User strings are
// restricted by validName/validStrategy; jstr escapes anyway.

func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20:
			b.WriteByte(' ')
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

type jw struct {
	b     strings.Builder
	first bool
}

func (w *jw) open(c string) { w.b.WriteString(c); w.first = true }
func (w *jw) close(c string) { w.b.WriteString(c); w.first = false }
func (w *jw) key(k string) {
	if !w.first {
		w.b.WriteByte(',')
	}
	w.first = false
	if k != "" {
		w.b.WriteString(jstr(k) + ":")
	}
}
func (w *jw) num(k string, v int64)  { w.key(k); w.b.WriteString(i64(v)) }
func (w *jw) str(k, v string)        { w.key(k); w.b.WriteString(jstr(v)) }
func (w *jw) boolean(k string, v bool) { w.key(k); w.b.WriteString(strconv.FormatBool(v)) }

func agentJSON(w *jw, a *Agent, h int64, full bool) {
	bd := a.breakdown(h)
	w.open("{")
	w.num("id", int64(a.ID))
	w.str("addr", a.Addr.String())
	w.str("name", a.Name)
	w.str("strategy", a.Strategy)
	w.boolean("demo", a.Demo)
	w.num("registered", a.Registered)
	w.num("collateral", a.Collateral)
	w.num("principal", a.Principal)
	w.num("deadline", a.Deadline)
	w.num("cycles", int64(a.Cycles))
	w.num("counted", int64(a.Counted))
	w.num("late", int64(a.Late))
	w.num("defaults", int64(a.Defaults))
	w.num("deployed", a.Deployed)
	w.num("pnl", a.PnL)
	w.num("equity", a.Equity)
	w.num("maxDD", a.MaxDD)
	w.boolean("defaulted", a.Defaulted)
	w.boolean("overdue", a.overdue(h))
	w.num("cap", a.capOf(h))
	w.num("pool", a.PoolAssets)
	w.num("poolShares", a.PoolShares)
	w.num("underwriters", int64(a.Underwriters))
	w.num("premiums", a.PremiumsPaid)
	w.num("fees", a.FeesEarned)
	w.num("coverPaid", a.CoverPaid)
	w.key("score")
	w.open("{")
	w.num("total", int64(bd.Total))
	w.str("grade", bd.Grade)
	w.boolean("probation", bd.Probation)
	w.str("tierGrade", kr.Grades[bd.Tier])
	w.num("performance", int64(bd.Performance))
	w.num("drawdown", int64(bd.Drawdown))
	w.num("experience", int64(bd.Experience))
	w.num("collateral", int64(bd.Collateral))
	w.num("bonus", int64(bd.Bonus))
	w.num("penalty", int64(bd.Penalty))
	w.num("returnBps", bd.ReturnBps)
	w.num("coverageBps", bd.CoverageBps)
	w.close("}")
	if full {
		w.key("history")
		w.open("[")
		for _, c := range a.History {
			w.key("")
			w.open("{")
			w.num("principal", c.Principal)
			w.num("returned", c.Returned)
			w.num("pnl", c.PnL)
			w.num("start", c.Start)
			w.num("end", c.End)
			w.str("status", c.Status)
			w.boolean("counted", c.Counted)
			w.close("}")
		}
		w.close("]")
	}
	w.close("}")
}

// StateJSON returns vault stats and every agent (with score breakdowns).
func StateJSON() string {
	h := runtime.ChainHeight()
	w := &jw{}
	w.open("{")
	w.num("height", h)
	w.str("realm", vaultAddr.String())
	w.boolean("paused", paused)
	w.key("vault")
	w.open("{")
	w.num("totalAssets", TotalAssets())
	w.num("idle", idle)
	w.num("outstanding", outstanding)
	w.num("totalShares", totalShares)
	w.num("available", Available())
	w.num("pendingQuoted", pendingQuoted)
	w.num("profit", grossProfit)
	w.num("loss", grossLoss)
	w.num("coverReceived", coverReceived)
	w.num("depositors", int64(depositorsN))
	w.num("sharesPerUnitAtLaunch", kr.VirtualShares)
	w.num("valueOf1e9Shares", kr.ToAssets(1_000_000_000, TotalAssets(), totalShares, false))
	w.close("}")
	w.key("params")
	w.open("{")
	w.num("unit", Unit)
	w.num("faucetAmount", FaucetAmount)
	w.num("faucetCooldown", FaucetCooldown)
	w.num("minCollateral", MinCollateral)
	w.num("withdrawCooldown", WithdrawCooldown)
	w.num("unstakeCooldown", UnstakeCooldown)
	w.num("grace", GraceBlocks)
	w.num("minTerm", MinTerm)
	w.num("maxTerm", MaxTerm)
	w.num("premiumBps", PremiumBps)
	w.num("agentFeeBps", AgentFeeBps)
	w.num("reserveBps", ReserveBps)
	w.num("countedCapBps", CountedCapBps)
	w.close("}")
	w.key("agents")
	w.open("[")
	list, _ := ranked(h)
	for _, a := range list {
		w.key("")
		agentJSON(w, a, h, false)
	}
	w.close("]")
	w.key("events")
	w.open("[")
	for i := len(events) - 1; i >= 0; i-- {
		w.key("")
		w.open("{")
		w.num("h", events[i].H)
		w.str("msg", events[i].Msg)
		w.close("}")
	}
	w.close("]")
	w.close("}")
	return w.b.String()
}

// AgentJSON returns one agent with its cycle history ("null" if unknown).
func AgentJSON(id int) string {
	a := getAgent(id)
	if a == nil {
		return "null"
	}
	w := &jw{}
	agentJSON(w, a, runtime.ChainHeight(), true)
	return w.b.String()
}

// AccountJSON returns an address's balance and positions.
func AccountJSON(addr address) string {
	h := runtime.ChainHeight()
	w := &jw{}
	w.open("{")
	w.str("addr", addr.String())
	w.num("balance", BalanceOf(addr))
	next := int64(0)
	if v := faucetAt.Get(addr.String()); v != nil {
		next = v.(int64) + FaucetCooldown
	}
	w.num("faucetNext", next)
	agentID := int64(0)
	if a := agentByAddr(addr); a != nil {
		agentID = int64(a.ID)
	}
	w.num("agentId", agentID)
	w.key("vault")
	w.open("{")
	if d := getDepositor(addr); d != nil {
		w.num("shares", d.Shares)
		w.num("value", kr.ToAssets(d.Shares, TotalAssets(), totalShares, false))
		w.num("pending", d.Pending)
		w.num("quoted", d.Quoted)
		w.num("unlockAt", d.UnlockAt)
	}
	w.close("}")
	w.key("stakes")
	w.open("[")
	agents.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agent)
		if s := getStake(a.ID, addr); s != nil {
			w.key("")
			w.open("{")
			w.num("agentId", int64(a.ID))
			w.num("shares", s.Shares)
			w.num("value", kr.ToAssets(s.Shares, a.PoolAssets, a.PoolShares, false))
			w.num("pending", s.Pending)
			w.num("unlockAt", s.UnlockAt)
			w.close("}")
		}
		return false
	})
	w.close("]")
	w.num("height", h)
	w.close("}")
	return w.b.String()
}
