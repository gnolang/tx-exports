package mandate

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nym-terrakin009/policy"
)

// SimulateSpend evaluates an agent spend against live vault & mandate state
// without mutating storage or moving coins. Designed for vm/qeval dry-runs.
func SimulateSpend(vaultID string, agent address, recipient address, amount int64, actionTag string) string {
	raw := vaults.Get(vaultID)
	if raw == nil {
		return `{"ok":false,"outcome":"DENY","reasonCode":"VAULT_NOT_FOUND","reason":"vault does not exist","vaultBalance":0,"windowUsed":0,"windowRemaining":0}`
	}
	v := raw.(*Vault)
	h := runtime.ChainHeight()
	m := getMandate(v, agent)
	if m == nil {
		return `{"ok":false,"outcome":"DENY","reasonCode":"NO_MANDATE","reason":"no mandate issued for agent","vaultBalance":` +
			strconv.FormatInt(v.Balance, 10) + `,"windowUsed":0,"windowRemaining":0}`
	}

	eff := effectivePolicy(v, m)
	tag := strings.TrimSpace(actionTag)
	if tag == "" {
		tag = "spend"
	}
	dec := policy.Evaluate(eff, m.Tracker, policy.Request{
		Recipient:     recipient,
		Amount:        amount,
		ActionTag:     tag,
		CurrentHeight: h,
	})

	insufficient := dec.Outcome == policy.OutcomeAllowInstant && v.Balance < amount
	queueFull := dec.Outcome == policy.OutcomeEscalatePending && v.PendingCount >= MaxPendingEscalations
	outcome := string(dec.Outcome)
	code := dec.ReasonCode
	reason := dec.Reason
	if insufficient {
		outcome = string(policy.OutcomeDeny)
		code = "INSUFFICIENT_VAULT_BALANCE"
		reason = "vault balance is lower than requested amount"
	} else if queueFull {
		outcome = string(policy.OutcomeDeny)
		code = "QUEUE_FULL"
		reason = "vault pending escalation queue reached capacity"
	}

	return `{"ok":` + boolJSON(outcome == string(policy.OutcomeAllowInstant)) +
		`,"outcome":` + jsonStr(outcome) +
		`,"reasonCode":` + jsonStr(code) +
		`,"reason":` + jsonStr(reason) +
		`,"vaultBalance":` + strconv.FormatInt(v.Balance, 10) +
		`,"windowUsed":` + strconv.FormatInt(dec.WindowUsed, 10) +
		`,"windowRemaining":` + strconv.FormatInt(dec.WindowRemaining, 10) +
		`,"height":` + strconv.FormatInt(h, 10) +
		`,"vaultFrozen":` + boolJSON(v.Frozen) + `}`
}

// GetOverviewJSON returns protocol-wide stats and a summary array of vaults.
func GetOverviewJSON() string {
	h := runtime.ChainHeight()
	bnk := banker.NewReadonlyBanker()
	realmBal := bnk.GetCoin(unsafe.CurrentRealm().Address(), "ugnot")

	var sb strings.Builder
	sb.WriteString(`{"height":`)
	sb.WriteString(strconv.FormatInt(h, 10))
	sb.WriteString(`,"realmBalance":`)
	sb.WriteString(strconv.FormatInt(realmBal, 10))
	sb.WriteString(`,"vaultCount":`)
	sb.WriteString(strconv.Itoa(vaults.Size()))
	sb.WriteString(`,"totalAudits":`)
	sb.WriteString(strconv.FormatInt(totalAuditCount, 10))
	sb.WriteString(`,"totalEscalations":`)
	sb.WriteString(strconv.FormatInt(totalEscalations, 10))
	sb.WriteString(`,"totalFrozenEvents":`)
	sb.WriteString(strconv.FormatInt(totalFrozenEvents, 10))
	sb.WriteString(`,"vaults":[`)

	for i, vid := range vaultOrder {
		if i > 0 {
			sb.WriteString(",")
		}
		raw := vaults.Get(vid)
		if raw == nil {
			continue
		}
		v := raw.(*Vault)
		sb.WriteString(`{"id":`)
		sb.WriteString(jsonStr(v.ID))
		sb.WriteString(`,"label":`)
		sb.WriteString(jsonStr(v.Label))
		sb.WriteString(`,"owner":`)
		sb.WriteString(jsonStr(v.Owner.String()))
		sb.WriteString(`,"guardian":`)
		sb.WriteString(jsonStr(v.Guardian.String()))
		sb.WriteString(`,"balance":`)
		sb.WriteString(strconv.FormatInt(v.Balance, 10))
		sb.WriteString(`,"totalDeposited":`)
		sb.WriteString(strconv.FormatInt(v.TotalDeposited, 10))
		sb.WriteString(`,"totalSpent":`)
		sb.WriteString(strconv.FormatInt(v.TotalSpent, 10))
		sb.WriteString(`,"frozen":`)
		sb.WriteString(boolJSON(v.Frozen))
		sb.WriteString(`,"mandateCount":`)
		sb.WriteString(strconv.Itoa(v.Mandates.Size()))
		sb.WriteString(`,"pendingCount":`)
		sb.WriteString(strconv.FormatInt(v.PendingCount, 10))
		sb.WriteString(`,"auditCount":`)
		sb.WriteString(strconv.Itoa(v.AuditLog.Size()))
		sb.WriteString(`}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetVaultJSON returns full live state for one vault (mandates, escalations, last 50 audits).
func GetVaultJSON(vaultID string) string {
	raw := vaults.Get(vaultID)
	if raw == nil {
		return `{"error":"vault not found"}`
	}
	v := raw.(*Vault)
	h := runtime.ChainHeight()

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(jsonStr(v.ID))
	sb.WriteString(`,"label":`)
	sb.WriteString(jsonStr(v.Label))
	sb.WriteString(`,"owner":`)
	sb.WriteString(jsonStr(v.Owner.String()))
	sb.WriteString(`,"guardian":`)
	sb.WriteString(jsonStr(v.Guardian.String()))
	sb.WriteString(`,"balance":`)
	sb.WriteString(strconv.FormatInt(v.Balance, 10))
	sb.WriteString(`,"totalDeposited":`)
	sb.WriteString(strconv.FormatInt(v.TotalDeposited, 10))
	sb.WriteString(`,"totalSpent":`)
	sb.WriteString(strconv.FormatInt(v.TotalSpent, 10))
	sb.WriteString(`,"frozen":`)
	sb.WriteString(boolJSON(v.Frozen))
	sb.WriteString(`,"createdHeight":`)
	sb.WriteString(strconv.FormatInt(v.CreatedHeight, 10))
	sb.WriteString(`,"height":`)
	sb.WriteString(strconv.FormatInt(h, 10))
	sb.WriteString(`,"pendingCount":`)
	sb.WriteString(strconv.FormatInt(v.PendingCount, 10))
	sb.WriteString(`,"maxPendingEscalations":`)
	sb.WriteString(strconv.Itoa(MaxPendingEscalations))
	sb.WriteString(`,"escalationTTLBlocks":`)
	sb.WriteString(strconv.FormatInt(v.EscalationTTLBlocks, 10))

	// Mandates
	sb.WriteString(`,"mandates":[`)
	mFirst := true
	v.Mandates.Iterate("", "", func(_ string, val any) bool {
		m := val.(*AgentMandate)
		if !mFirst {
			sb.WriteString(",")
		}
		mFirst = false
		used, _ := m.Tracker.SpentInWindow(h, m.Policy.WindowBlocks)
		rem := int64(0)
		if m.Policy.WindowBudget > used {
			rem = m.Policy.WindowBudget - used
		}
		sb.WriteString(`{"agent":`)
		sb.WriteString(jsonStr(m.Agent.String()))
		sb.WriteString(`,"label":`)
		sb.WriteString(jsonStr(m.Label))
		sb.WriteString(`,"revoked":`)
		sb.WriteString(boolJSON(m.Revoked))
		sb.WriteString(`,"autoApproveMax":`)
		sb.WriteString(strconv.FormatInt(m.Policy.AutoApproveMax, 10))
		sb.WriteString(`,"hardCapMax":`)
		sb.WriteString(strconv.FormatInt(m.Policy.HardCapMax, 10))
		sb.WriteString(`,"windowBlocks":`)
		sb.WriteString(strconv.FormatInt(m.Policy.WindowBlocks, 10))
		sb.WriteString(`,"windowBudget":`)
		sb.WriteString(strconv.FormatInt(m.Policy.WindowBudget, 10))
		sb.WriteString(`,"windowUsed":`)
		sb.WriteString(strconv.FormatInt(used, 10))
		sb.WriteString(`,"windowRemaining":`)
		sb.WriteString(strconv.FormatInt(rem, 10))
		sb.WriteString(`,"escalateNewRecipient":`)
		sb.WriteString(boolJSON(m.Policy.EscalateNewRecipient))
		sb.WriteString(`,"expiryHeight":`)
		sb.WriteString(strconv.FormatInt(m.Policy.ExpiryHeight, 10))
		sb.WriteString(`,"totalExecuted":`)
		sb.WriteString(strconv.FormatInt(m.TotalExecuted, 10))
		sb.WriteString(`,"txCount":`)
		sb.WriteString(strconv.FormatInt(m.TxCount, 10))
		sb.WriteString(`,"allowedRecipients":[`)
		for i, r := range m.Policy.AllowedRecipients {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(jsonStr(r.String()))
		}
		sb.WriteString(`],"allowedActions":[`)
		for i, a := range m.Policy.AllowedActions {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(jsonStr(a))
		}
		sb.WriteString(`]}`)
		return false
	})
	sb.WriteString(`]`)

	// Escalations (newest first, bounded: all pending + up to 50 latest resolved)
	sb.WriteString(`,"escalations":[`)
	eFirst := true
	resolvedCount := 0
	pendingSeen := int64(0)
	v.Escalations.ReverseIterate("", "", func(_ string, val any) bool {
		e := val.(*Escalation)
		if e.Status == StatusPending {
			pendingSeen++
		} else {
			if resolvedCount >= 50 {
				return pendingSeen >= v.PendingCount
			}
			resolvedCount++
		}
		if !eFirst {
			sb.WriteString(",")
		}
		eFirst = false
		sb.WriteString(`{"id":`)
		sb.WriteString(jsonStr(e.ID))
		sb.WriteString(`,"agent":`)
		sb.WriteString(jsonStr(e.Agent.String()))
		sb.WriteString(`,"recipient":`)
		sb.WriteString(jsonStr(e.Recipient.String()))
		sb.WriteString(`,"amount":`)
		sb.WriteString(strconv.FormatInt(e.Amount, 10))
		sb.WriteString(`,"actionTag":`)
		sb.WriteString(jsonStr(e.ActionTag))
		sb.WriteString(`,"memo":`)
		sb.WriteString(jsonStr(e.Memo))
		sb.WriteString(`,"reasonCode":`)
		sb.WriteString(jsonStr(e.ReasonCode))
		sb.WriteString(`,"callerRealm":`)
		sb.WriteString(jsonStr(e.CallerRealm))
		sb.WriteString(`,"isVaultSpend":`)
		sb.WriteString(boolJSON(e.IsVaultSpend))
		sb.WriteString(`,"status":`)
		sb.WriteString(jsonStr(e.Status))
		sb.WriteString(`,"createdHeight":`)
		sb.WriteString(strconv.FormatInt(e.CreatedHeight, 10))
		sb.WriteString(`,"expiresHeight":`)
		sb.WriteString(strconv.FormatInt(e.ExpiresHeight, 10))
		sb.WriteString(`,"expired":`)
		sb.WriteString(boolJSON(e.Status == StatusPending && e.ExpiresHeight > 0 && h > e.ExpiresHeight))
		sb.WriteString(`,"resolvedHeight":`)
		sb.WriteString(strconv.FormatInt(e.ResolvedHeight, 10))
		sb.WriteString(`,"resolutionNote":`)
		sb.WriteString(jsonStr(e.ResolutionNote))
		sb.WriteString(`}`)
		return false
	})
	sb.WriteString(`]`)

	// Audit receipts (last 50, newest first)
	sb.WriteString(`,"audits":[`)
	aFirst := true
	count := 0
	v.AuditLog.ReverseIterate("", "", func(_ string, val any) bool {
		if count >= 50 {
			return true
		}
		a := val.(*AuditReceipt)
		if !aFirst {
			sb.WriteString(",")
		}
		aFirst = false
		count++
		sb.WriteString(`{"id":`)
		sb.WriteString(jsonStr(a.ID))
		sb.WriteString(`,"height":`)
		sb.WriteString(strconv.FormatInt(a.Height, 10))
		sb.WriteString(`,"actor":`)
		sb.WriteString(jsonStr(a.Actor.String()))
		sb.WriteString(`,"recipient":`)
		sb.WriteString(jsonStr(a.Recipient.String()))
		sb.WriteString(`,"amount":`)
		sb.WriteString(strconv.FormatInt(a.Amount, 10))
		sb.WriteString(`,"actionTag":`)
		sb.WriteString(jsonStr(a.ActionTag))
		sb.WriteString(`,"outcome":`)
		sb.WriteString(jsonStr(a.Outcome))
		sb.WriteString(`,"reasonCode":`)
		sb.WriteString(jsonStr(a.ReasonCode))
		sb.WriteString(`,"memo":`)
		sb.WriteString(jsonStr(a.Memo))
		sb.WriteString(`,"callerRealm":`)
		sb.WriteString(jsonStr(a.CallerRealm))
		sb.WriteString(`}`)
		return false
	})
	sb.WriteString(`]}`)
	return sb.String()
}

func boolJSON(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func jsonStr(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
