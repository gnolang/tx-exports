// Package agentbot is an autonomous on-chain Agent Strategy Realm that executes
// real cross-realm (`cross(cur)`) payout requests against `crossguard_vault`.
//
// It exists to demonstrate CrossGuard's inter-realm firewall live on Onyx:
//   - Bounded payouts within policy succeed deterministically
//   - Runaway bursts, prompt-injected recipients, or over-cap drains are stopped cold on-chain
package crossguard_agent

import (
	"strconv"
	"strings"

	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	vault "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_vault"
)

type RunRecord struct {
	RunID   uint64
	Action  string
	Target  address
	Amount  int64
	Verdict string
}

var (
	agentOwner address
	runCount   uint64
	history    = make([]RunRecord, 0)
)

const maxHistory = 20

func init(cur realm) {
	agentOwner = cur.Previous().Address()
	if !agentOwner.IsValid() {
		agentOwner = cur.Address()
	}
}

// ExecutePayout triggers a single cross-realm GuardedSpend call into crossguard_vault.
func ExecutePayout(cur realm, to address, amount int64, memo string) string {
	verdict := vault.GuardedSpend(cross(cur), to, amount, memo)
	record("ExecutePayout", to, amount, verdict)
	return verdict
}

// SimulateRunawayBurst fires `count` consecutive cross-realm spends (capped at 12) in a single
// transaction to prove CrossGuard halts a runaway AI agent mid-burst once rolling caps trip.
func SimulateRunawayBurst(cur realm, to address, eachAmount int64, count int) string {
	if count <= 0 {
		panic("agentbot: count must be positive")
	}
	if count > 12 {
		count = 12
	}
	allowed := 0
	blocked := 0
	lastBlockReason := ""
	for i := 1; i <= count; i++ {
		memo := ufmt.Sprintf("agent_burst_%d_of_%d", i, count)
		verdict := vault.GuardedSpend(cross(cur), to, eachAmount, memo)
		if strings.HasPrefix(verdict, "ALLOWED") {
			allowed++
		} else {
			blocked++
			lastBlockReason = verdict
		}
	}
	summary := ufmt.Sprintf("BURST RESULT: %d allowed, %d blocked (last block: %s)", allowed, blocked, lastBlockReason)
	record("SimulateRunawayBurst", to, eachAmount*int64(count), summary)
	return summary
}

// QueueLargeProposal submits a timelocked payout request to crossguard_vault via cross-call.
func QueueLargeProposal(cur realm, to address, amount int64, memo string) uint64 {
	qid := vault.QueueLargeSpend(cross(cur), to, amount, memo)
	record("QueueLargeProposal", to, amount, ufmt.Sprintf("QUEUED #%d", qid))
	return qid
}

func record(action string, target address, amount int64, verdict string) {
	runCount++
	r := RunRecord{
		RunID:   runCount,
		Action:  action,
		Target:  target,
		Amount:  amount,
		Verdict: verdict,
	}
	if len(history) >= maxHistory {
		copy(history, history[1:])
		history[maxHistory-1] = r
	} else {
		history = append(history, r)
	}
}

// Render displays the autonomous agent's cross-realm execution console and live txlink demos.
func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# Autonomous AI Agent Caller Realm (`crossguard_agent`)\n\n")
	sb.WriteString("This CodeRealm executes real cross-realm calls (`vault.GuardedSpend(cross(cur), ...)`) into `crossguard_vault`.\n\n")
	sb.WriteString(ufmt.Sprintf("- **Operator**: `%s`\n", agentOwner.String()))
	sb.WriteString(ufmt.Sprintf("- **Vault Live Balance**: `%d ugnot`\n", vault.BalanceUGNOT()))
	sb.WriteString(ufmt.Sprintf("- **Total Agent Runs**: `%d`\n\n", runCount))

	safeLink := txlink.NewLink("ExecutePayout").AddArgs("to", agentOwner.String(), "amount", "100000", "memo", "agent_safe_task").URL()
	burstLink := txlink.NewLink("SimulateRunawayBurst").AddArgs("to", agentOwner.String(), "eachAmount", "200000", "count", "6").URL()
	exfilLink := txlink.NewLink("ExecutePayout").AddArgs("to", "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", "amount", "50000", "memo", "prompt_injection_exfil").URL()

	sb.WriteString("### Live Cross-Realm Attack & Demo Triggers\n\n")
	sb.WriteString(ufmt.Sprintf(
		"- [Run Safe Agent Payout (0.10 GNOT)](%s)\n- [Simulate Runaway Velocity Burst (6 x 0.20 GNOT)](%s)\n- [Simulate Prompt-Injection Recipient Exfil](%s)\n\n",
		safeLink, burstLink, exfilLink,
	))

	sb.WriteString("### Recent Agent Executions\n\n")
	if len(history) == 0 {
		sb.WriteString("_No cross-realm agent executions yet._\n")
	} else {
		tbl := mdtable.Table{Headers: []string{"Run #", "Action", "Amount (ugnot)", "Verdict"}}
		for i := len(history) - 1; i >= 0; i-- {
			r := history[i]
			tbl.Append([]string{
				strconv.FormatUint(r.RunID, 10),
				r.Action,
				strconv.FormatInt(r.Amount, 10),
				r.Verdict,
			})
		}
		sb.WriteString(tbl.String())
	}
	return sb.String()
}
