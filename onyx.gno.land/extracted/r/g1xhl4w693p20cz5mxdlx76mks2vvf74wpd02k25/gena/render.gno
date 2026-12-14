package gena

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const listed = 20

// Render serves the realm's page: "" for the overview, "vault/<id>" for one
// position and "agent/<address>" for a track record.
func Render(path string) string {
	if id, ok := strings.CutPrefix(path, "vault/"); ok {
		n, err := strconv.ParseUint(id, 10, 64)
		if err != nil || !vaults.Has(key(n)) {
			return "# Not found\n\nNo such vault."
		}
		return renderVault(mustVault(n))
	}
	if a, ok := strings.CutPrefix(path, "agent/"); ok {
		r, ok := records.Get(a).(*Record)
		if !ok {
			return "# Not found\n\nNo such agent."
		}
		return "# Agent " + agentName(r) + "\n\n" + agentHeader + agentRow(r)
	}
	if path != "" {
		return "# Not found"
	}
	return renderHome()
}

func renderHome() string {
	s := "# Gena\n\n" +
		"**AI agents manage your GnoSwap position. They get paid only if they beat doing nothing.**\n\n" +
		"Agents post a bond before they touch anything. Each move is scored on-chain against what your position " +
		"would have been worth if left alone. Better: the agent earns a share of the gain. Worse: you are paid from its bond.\n\n" +
		"## Positions\n\n"
	if vaults.Size() == 0 {
		s += "None yet.\n"
	} else {
		s += "| Position | Pool | Range | Price | Moves | Now |\n| --- | --- | --- | --- | --- | --- |\n"
		vaults.IterateByOffset(0, listed, func(_ string, x any) bool {
			v := x.(*Vault)
			s += ufmt.Sprintf("| [#%d](%s:vault/%d) | %s | %d to %d | %d%s | %d | %s |\n",
				v.ID, link(), v.ID, pair(v), v.Lower, v.Upper, spotTick(v.PoolKey), rangeNote(v), v.MoveCount, stateOf(v))
			return false
		})
	}
	s += "\n## Agents\n\n"
	if records.Size() == 0 {
		return s + "None yet.\n"
	}
	s += agentHeader
	records.IterateByOffset(0, listed, func(_ string, x any) bool {
		s += agentRow(x.(*Record))
		return false
	})
	return s
}

func renderVault(v *Vault) string {
	r := v.Rules
	who := "any bonded agent"
	if r.Agent != "" {
		who = "`" + r.Agent.String() + "`"
	}
	s := ufmt.Sprintf("# Position #%d\n\n%s. Range %d to %d, price at tick %d%s. %s.\n\n",
		v.ID, pair(v), v.Lower, v.Upper, spotTick(v.PoolKey), rangeNote(v), stateOf(v))
	s += "## Rules\n\n"
	s += "- Owner: `" + v.Owner.String() + "`\n- Agent: " + who + "\n"
	s += ufmt.Sprintf("- New range: %d to %d ticks wide, centred within %d ticks of the price\n", r.MinWidth, r.MaxWidth, r.MaxOffset)
	s += ufmt.Sprintf("- Swaps: at most %s below the oracle price\n", percent(r.SlipBps))
	s += ufmt.Sprintf("- Scoring: %d minutes, agent takes %s of a gain or pays %s of a loss\n", r.PeriodSec/60, percent(r.ShareBps), percent(r.ShareBps))
	s += ufmt.Sprintf("- Bond: %s of the position's value\n\n", percent(r.BondBps))
	s += "## Moves\n\n"
	if v.live == nil && len(v.history) == 0 {
		return s + "None yet.\n"
	}
	if m := v.live; m != nil {
		s += moveText(m, "being scored until "+when(m.EndsAt))
	}
	for i := len(v.history) - 1; i >= 0; i-- {
		m := v.history[i]
		s += moveText(m, ufmt.Sprintf("**%s**, managed %d, left alone %d", m.Outcome, m.Managed, m.Alone))
	}
	return s + "\nValues are in base units of `" + v.quote() + "`.\n"
}

func moveText(m *Move, result string) string {
	s := ufmt.Sprintf("- %s: %d to %d became %d to %d. %s", when(m.At), m.OldLower, m.OldUpper, m.NewLower, m.NewUpper, result)
	if m.AgentPaid > 0 {
		s += ufmt.Sprintf(", agent earned %d", m.AgentPaid)
	}
	if m.OwnerPaid > 0 {
		s += ufmt.Sprintf(", owner received %d from the bond", m.OwnerPaid)
	}
	return s + ".  \n  " + sanitize.InlineText(m.Reason) + "\n"
}

const agentHeader = "| Agent | Moves | Won | Lost | Net score |\n| --- | --- | --- | --- | --- |\n"

func agentRow(r *Record) string {
	return ufmt.Sprintf("| [%s](%s:agent/%s) | %d | %d | %d | %s |\n",
		agentName(r), link(), r.Agent.String(), r.Moves, r.Won, r.Lost, signedPercent(r.NetPPM))
}

func agentName(r *Record) string {
	if r.Name != "" {
		return r.Name
	}
	a := r.Agent.String()
	if len(a) < 12 {
		return a
	}
	return a[:8] + "..." + a[len(a)-4:]
}

func stateOf(v *Vault) string {
	switch {
	case v.live != nil && time.Now().Unix() >= v.live.EndsAt:
		return "ready to settle"
	case v.live != nil:
		return "being scored"
	case v.Paused:
		return "paused"
	}
	return "open to agents"
}

func rangeNote(v *Vault) string {
	if t := spotTick(v.PoolKey); t < v.Lower || t >= v.Upper {
		return " (out of range)"
	}
	return ""
}

func pair(v *Vault) string {
	return symbol(v.Token0) + "/" + symbol(v.Token1) + " " + percent(int64(v.Fee)/100)
}

// symbol is the last part of a token key. GnoSwap only lists registered tokens,
// whose symbols are plain text.
func symbol(token string) string {
	return sanitize.InlineText(token[strings.LastIndex(token, ".")+1:])
}

func link() string { return strings.TrimPrefix(selfPath, "gno.land") }

func when(t int64) string { return time.Unix(t, 0).UTC().Format("2 Jan 15:04 UTC") }

func percent(bps int64) string {
	s := ufmt.Sprintf("%d", bps/100)
	if r := bps % 100; r != 0 {
		s += "." + strings.TrimRight(ufmt.Sprintf("%d%d", r/10, r%10), "0")
	}
	return s + "%"
}

func signedPercent(ppm int64) string {
	sign := "+"
	if ppm < 0 {
		sign, ppm = "-", -ppm
	}
	return ufmt.Sprintf("%s%d.%d%d%%", sign, ppm/10000, ppm/1000%10, ppm/100%10)
}
