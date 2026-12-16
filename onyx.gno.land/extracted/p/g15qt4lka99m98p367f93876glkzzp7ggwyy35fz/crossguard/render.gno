package crossguard

import (
	"strconv"
	"strings"

	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/ufmt/v0"
)

// RenderSummary renders a compact Markdown status block for embedding inside any host Realm's Render().
func (e *Engine) RenderSummary(auditLimit int) string {
	var sb strings.Builder
	st := e.Stats()
	p := e.policy

	// 1. Status banner via gno.land/p/nt/mdalert/v0
	if st.Paused {
		sb.WriteString(mdalert.Alert{
			Type:    mdalert.TypeCaution,
			Title:   "CIRCUIT BREAKER ENGAGED — ALL GUARDED ACTIONS FROZEN",
			Message: ufmt.Sprintf("Reason: `%s` (paused at unix `%d`). Only owner (`%s`) can unpause.", st.PauseReason, st.PausedAt, shortAddr(e.owner)),
		}.String())
	} else {
		sb.WriteString(mdalert.Alert{
			Type:    mdalert.TypeSuccess,
			Title:   "CROSSGUARD FIREWALL ACTIVE",
			Message: ufmt.Sprintf("Allowed: **%d** (`%s`) | Blocked: **%d** (`%s`) | Pending Timelocks: **%d**", st.TotalAllowed, FormatUGNOT(st.TotalVolumeAllowed), st.TotalDenied, FormatUGNOT(st.TotalVolumeBlocked), st.PendingQueued),
		}.String())
	}
	sb.WriteString("\n\n")

	// 2. Rolling Window Utilization Bars
	sb.WriteString("### Rolling Window Utilization\n\n")
	if p.WindowSeconds > 0 {
		sb.WriteString(ufmt.Sprintf("- **Window**: `%ds` rolling\n", p.WindowSeconds))
		sb.WriteString(ufmt.Sprintf("- **Spend Budget**: `%s` — %s / %s\n", progressBar(st.WindowSpendUsed, st.WindowSpendCap, 16), FormatUGNOT(st.WindowSpendUsed), FormatUGNOT(st.WindowSpendCap)))
		sb.WriteString(ufmt.Sprintf("- **Call Velocity**: `%s` — %d / %d calls\n\n", progressBar(st.WindowCallsUsed, st.WindowCallsCap, 16), st.WindowCallsUsed, st.WindowCallsCap))
	} else {
		sb.WriteString("- Rolling time-window disabled.\n\n")
	}

	// 3. Active Policy Matrix
	sb.WriteString("### Active Policy Rules\n\n")
	polTbl := mdtable.Table{Headers: []string{"Rule", "Setting", "Security Effect"}}
	polTbl.Append([]string{"Deny Ephemeral MsgRun", boolBadge(p.DenyEphemeralRun), "Blocks ad-hoc `gnokey maketx run` (/e/) bypasses"})
	polTbl.Append([]string{"Cross-Realm Calls", boolBadge(p.AllowCodeRealms), ufmt.Sprintf("%d allowlisted CodeRealm(s)", st.AllowedRealmCount)})
	polTbl.Append([]string{"Restrict EOA Callers", boolBadge(p.RestrictCallers), ufmt.Sprintf("%d allowlisted address(es)", st.AllowedCallerCount)})
	polTbl.Append([]string{"Restrict Recipients", boolBadge(p.RestrictRecipients), ufmt.Sprintf("%d allowlisted destination(s)", st.AllowedRecipCount)})
	polTbl.Append([]string{"Per-Tx Hard Cap", FormatUGNOT(p.MaxPerTx), "Max spend per single call"})
	polTbl.Append([]string{"Timelock Threshold", ufmt.Sprintf("%s (delay %ds)", FormatUGNOT(p.TimelockThreshold), p.TimelockDelaySec), "Spends above threshold require Queue + Delay"})
	polTbl.Append([]string{"v1.8.1 Session Key Guard", ufmt.Sprintf("ExpiryReq=%v | Cap=%s | %d calls", p.RequireSessionExpiry, FormatUGNOT(p.SessionMaxSpend), p.SessionMaxCalls), ufmt.Sprintf("%d revoked session key(s)", st.RevokedSessCount)})
	sb.WriteString(polTbl.String())
	sb.WriteString("\n")

	// 4. Allowlists snapshot
	sb.WriteString("### Boundary Allowlists\n\n")
	realms := e.AllowedRealms()
	if len(realms) == 0 {
		sb.WriteString("- **Allowed CodeRealms**: _(none)_\n")
	} else {
		sb.WriteString("- **Allowed CodeRealms**: `" + strings.Join(realms, "`, `") + "`\n")
	}
	recips := e.AllowedRecipients()
	if len(recips) == 0 {
		sb.WriteString("- **Allowed Recipients**: _(none)_\n")
	} else {
		sb.WriteString("- **Allowed Recipients**: `" + strings.Join(recips, "`, `") + "`\n")
	}
	sb.WriteString(ufmt.Sprintf("- **Owner**: `%s` | **Guardian (Freeze-Only)**: `%s`\n\n", e.owner.String(), e.guardian.String()))

	// 5. Pending Timelocks
	pending := e.PendingQueuedActions()
	if len(pending) > 0 {
		sb.WriteString("### Pending Timelock Queue\n\n")
		qTbl := mdtable.Table{Headers: []string{"ID", "Action", "Recipient", "Amount", "Executable At (Unix)", "Memo"}}
		for _, qa := range pending {
			qTbl.Append([]string{
				"#" + strconv.FormatUint(qa.ID, 10),
				qa.Action,
				shortAddr(qa.Recipient),
				FormatUGNOT(qa.Amount),
				strconv.FormatInt(qa.ExecutableAt, 10),
				qa.Memo,
			})
		}
		sb.WriteString(qTbl.String())
		sb.WriteString("\n")
	}

	// 6. Recent On-Chain Audit Log
	if auditLimit <= 0 {
		auditLimit = 12
	}
	decisions := e.RecentDecisions(auditLimit)
	sb.WriteString("### Live On-Chain Audit Log\n\n")
	if len(decisions) == 0 {
		sb.WriteString("_No evaluated transactions yet._\n")
	} else {
		aTbl := mdtable.Table{Headers: []string{"#", "Verdict", "Class", "Caller / Realm", "Amount (ugnot)", "Reason", "Memo"}}
		for _, d := range decisions {
			verdict := "BLOCKED"
			if d.Allowed {
				verdict = "ALLOWED"
			}
			who := shortAddr(d.CallerAddr)
			if d.CallerPkgPath != "" {
				who = "`" + d.CallerPkgPath + "`"
			}
			if d.IsSession {
				who += " [SESSION]"
			}
			aTbl.Append([]string{
				strconv.FormatUint(d.ID, 10),
				verdict,
				string(d.CallerClass),
				who,
				strconv.FormatInt(d.Amount, 10),
				"`" + string(d.Reason) + "`",
				d.Memo,
			})
		}
		sb.WriteString(aTbl.String())
	}

	return sb.String()
}

func progressBar(used, capVal int64, width int) string {
	if capVal <= 0 {
		return "[" + strings.Repeat("-", width) + "] unlimited"
	}
	pct := (used * 100) / capVal
	if pct > 100 {
		pct = 100
	}
	filled := int((used * int64(width)) / capVal)
	if filled > width {
		filled = width
	}
	if filled < 0 {
		filled = 0
	}
	return "[" + strings.Repeat("#", filled) + strings.Repeat(".", width-filled) + "] " + strconv.FormatInt(pct, 10) + "%"
}

func boolBadge(v bool) string {
	if v {
		return "ENABLED"
	}
	return "DISABLED"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}
