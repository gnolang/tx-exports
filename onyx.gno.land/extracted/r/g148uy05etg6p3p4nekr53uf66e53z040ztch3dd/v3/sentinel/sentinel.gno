// Package sentinel implements the TavernSentinel On-Chain AI Agent Firewall & Vault Registry.
// Built for modern Capability-based GnoVM (cur realm capability, Banker(bt, cur), and runtime.GetSessionInfo).
package sentinel

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	pguard "gno.land/p/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/sentinel"
)

// Vault binds an Owner, an AI Agent key, an on-chain Policy, and live Tracker state.
type Vault struct {
	ID            int64
	Name          string
	Owner         address
	Agent         address
	DepositUgnot  int64
	Policy        pguard.Policy
	Tracker       pguard.Tracker
	CreatedHeight int64
}

// Incident records every blocked or executed AI agent intent for deterministic auditing.
type Incident struct {
	ID          int64
	VaultID     int64
	VaultName   string
	Agent       address
	ViaSession  bool
	Target      string
	Method      string
	AmountUgnot int64
	Verdict     pguard.VerdictCode
	Reason      string
	Tripped     bool
	Height      int64
}

var (
	vaults         []*Vault
	auditLog       []Incident
	nextVaultID    int64 = 1
	nextIncidentID int64 = 1
)

func init() {
	seedPolicy := pguard.Policy{
		MaxSingleTxUgnot:  250_000,   // 0.25 GNOT per call
		WindowLimitUgnot:  1_000_000, // 1.00 GNOT per 200 blocks
		WindowBlocks:      200,
		MinCooldownBlocks: 1,
		MaxStrikes:        2,
		AllowedTargets:    []string{"gno.land/r/gnoswap/v1", "g17ern3287239487239487239487239487demo01"},
		AllowedMethods:    []string{"Swap", "Tip", "Transfer"},
	}
	v := &Vault{
		ID:            nextVaultID,
		Name:          "Genesis MCP Treasury Guard",
		Owner:         address("g1owner000000000000000000000000000demo01"),
		Agent:         address("g1agent000000000000000000000000000demo01"),
		DepositUgnot:  0,
		Policy:        seedPolicy,
		Tracker:       pguard.Tracker{},
		CreatedHeight: 0,
	}
	nextVaultID++
	vaults = append(vaults, v)
}

// RegisterVault creates a new AI-guarded vault and tracks any deposited ugnot via DepositUgnot.
func RegisterVault(
	cur realm,
	name string,
	agent address,
	maxSingleTxUgnot int64,
	windowLimitUgnot int64,
	windowBlocks int64,
	minCooldownBlocks int64,
	maxStrikes int64,
	csvTargets string,
	csvMethods string,
) int64 {
	caller := cur.Previous().Address()
	if strings.TrimSpace(name) == "" {
		panic("TavernSentinel: vault name cannot be empty")
	}

	pol := pguard.Policy{
		MaxSingleTxUgnot:  maxSingleTxUgnot,
		WindowLimitUgnot:  windowLimitUgnot,
		WindowBlocks:      windowBlocks,
		MinCooldownBlocks: minCooldownBlocks,
		MaxStrikes:        maxStrikes,
		AllowedTargets:    splitCSV(csvTargets),
		AllowedMethods:    splitCSV(csvMethods),
	}

	ok, reason := pguard.ValidatePolicy(pol)
	if !ok {
		panic("TavernSentinel invalid policy: " + reason)
	}

	id := nextVaultID
	nextVaultID++

	v := &Vault{
		ID:            id,
		Name:          strings.TrimSpace(name),
		Owner:         caller,
		Agent:         agent,
		DepositUgnot:  0,
		Policy:        pol,
		Tracker:       pguard.Tracker{},
		CreatedHeight: runtime.ChainHeight(),
	}
	vaults = append(vaults, v)

	chain.Emit("VaultRegistered",
		"vault_id", strconv.FormatInt(id, 10),
		"owner", string(caller),
		"agent", string(agent),
	)
	return id
}

// SyncVaultDeposit credits ugnot sent to the realm's bank balance into the specified vault accounting.
func SyncVaultDeposit(cur realm, vaultID int64, addedUgnot int64) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic("TavernSentinel: only vault owner can sync deposit")
	}
	if addedUgnot <= 0 {
		panic("TavernSentinel: deposit amount must be positive")
	}
	roBanker := banker.NewReadonlyBanker()
	actualRealmBal := roBanker.GetCoin(cur.Address(), "ugnot")
	totalAllocated := int64(0)
	for _, item := range vaults {
		totalAllocated += item.DepositUgnot
	}
	if totalAllocated+addedUgnot > actualRealmBal {
		panic("TavernSentinel: insufficient unallocated ugnot in realm bank account (attach -send to tx)")
	}
	v.DepositUgnot += addedUgnot
}

// ConfigurePolicy lets the vault owner hot-update guardrails without migrating funds.
func ConfigurePolicy(
	cur realm,
	vaultID int64,
	agent address,
	maxSingleTxUgnot int64,
	windowLimitUgnot int64,
	windowBlocks int64,
	minCooldownBlocks int64,
	maxStrikes int64,
	csvTargets string,
	csvMethods string,
) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic("TavernSentinel: only vault owner can update policy")
	}

	pol := pguard.Policy{
		MaxSingleTxUgnot:  maxSingleTxUgnot,
		WindowLimitUgnot:  windowLimitUgnot,
		WindowBlocks:      windowBlocks,
		MinCooldownBlocks: minCooldownBlocks,
		MaxStrikes:        maxStrikes,
		AllowedTargets:    splitCSV(csvTargets),
		AllowedMethods:    splitCSV(csvMethods),
	}
	ok, reason := pguard.ValidatePolicy(pol)
	if !ok {
		panic("TavernSentinel invalid policy: " + reason)
	}

	v.Agent = agent
	v.Policy = pol
}

// DryRunIntent allows any MCP server or AI agent to simulate an action free of state changes.
func DryRunIntent(vaultID int64, agent address, target string, method string, amountUgnot int64) string {
	v := mustGetVault(vaultID)
	dec := pguard.SimulatePolicy(v.Policy, v.Tracker, pguard.Intent{
		Agent:       agent,
		Authorized:  v.Agent,
		Target:      target,
		Method:      method,
		AmountUgnot: amountUgnot,
		BlockHeight: runtime.ChainHeight(),
	})
	status := "ALLOW"
	if !dec.Allowed {
		status = "BLOCK"
	}
	return status + " | code=" + string(dec.Code) +
		" | rem_window=" + strconv.FormatInt(dec.RemainingWindow, 10) +
		" | reason=" + dec.Reason
}

// ExecuteGuarded evaluates an AI agent's transaction intent (supports both EOA and Gno Session Keys!).
// Instead of panicking on policy violations (which would roll back the strike counter),
// TavernSentinel commits the violation strike & Circuit-Breaker state on-chain and returns the verdict.
func ExecuteGuarded(
	cur realm,
	vaultID int64,
	target string,
	method string,
	amountUgnot int64,
	recipientAddr address,
) string {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	// Native Gno Session-Key awareness (gnomcp / delegated AI session keys)
	_, _, _, isSession := runtime.GetSessionInfo()

	nextTracker, dec := pguard.ApplyIntent(v.Policy, v.Tracker, pguard.Intent{
		Agent:       caller,
		Authorized:  v.Agent,
		Target:      target,
		Method:      method,
		AmountUgnot: amountUgnot,
		BlockHeight: height,
	})

	if dec.Allowed && amountUgnot > 0 && v.DepositUgnot > 0 {
		if amountUgnot > v.DepositUgnot {
			dec.Allowed = false
			dec.Code = pguard.VerdictBlockInvalidAmount
			dec.Reason = "vault deposit insufficient for requested payout"
		} else if string(recipientAddr) != "" {
			v.DepositUgnot -= amountUgnot
			bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			bnk.SendCoins(cur.Address(), recipientAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
		}
	}

	v.Tracker = nextTracker

	inc := Incident{
		ID:          nextIncidentID,
		VaultID:     v.ID,
		VaultName:   v.Name,
		Agent:       caller,
		ViaSession:  isSession,
		Target:      target,
		Method:      method,
		AmountUgnot: amountUgnot,
		Verdict:     dec.Code,
		Reason:      dec.Reason,
		Tripped:     dec.TrippedBreaker,
		Height:      height,
	}
	nextIncidentID++
	auditLog = append(auditLog, inc)

	chain.Emit("SentinelVerdict",
		"vault_id", strconv.FormatInt(v.ID, 10),
		"verdict", string(dec.Code),
		"tripped", strconv.FormatBool(dec.TrippedBreaker),
		"session_key", strconv.FormatBool(isSession),
	)

	return string(dec.Code) + ": " + dec.Reason
}

// ResetCircuitBreaker allows ONLY the vault owner to unfreeze an agent after auditing incidents.
func ResetCircuitBreaker(cur realm, vaultID int64) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic("TavernSentinel: only vault owner can reset circuit breaker")
	}
	v.Tracker.CircuitOpen = false
	v.Tracker.ConsecutiveStrikes = 0

	auditLog = append(auditLog, Incident{
		ID:          nextIncidentID,
		VaultID:     v.ID,
		VaultName:   v.Name,
		Agent:       caller,
		ViaSession:  false,
		Target:      "sentinel://circuit-breaker",
		Method:      "ResetCircuitBreaker",
		AmountUgnot: 0,
		Verdict:     pguard.VerdictAllow,
		Reason:      "Owner manually audited logs and reset Circuit Breaker",
		Tripped:     false,
		Height:      runtime.ChainHeight(),
	})
	nextIncidentID++
}

// WithdrawOwner allows the vault owner to reclaim deposited ugnot at any time.
func WithdrawOwner(cur realm, vaultID int64, amountUgnot int64) {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.Owner {
		panic("TavernSentinel: only vault owner can withdraw")
	}
	if amountUgnot <= 0 || amountUgnot > v.DepositUgnot {
		panic("TavernSentinel: invalid withdrawal amount")
	}
	v.DepositUgnot -= amountUgnot
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
}

// ------------------------------------------------------------------------------
// NATIVE GNOWEB MULTI-ROUTE UI: Render(path string) string
// ------------------------------------------------------------------------------
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "incidents" {
		return renderIncidentsPage()
	}
	if strings.HasPrefix(clean, "vault/") {
		idStr := strings.TrimPrefix(clean, "vault/")
		id, err := strconv.ParseInt(idStr, 10, 64)
		if err != nil {
			return "# 404 — Invalid Vault ID\n\nReturn to [Dashboard](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel)"
		}
		return renderVaultDetail(id)
	}
	return renderDashboard()
}

func renderDashboard() string {
	var sb strings.Builder

	totalExec := int64(0)
	totalBlock := int64(0)
	trippedCount := int64(0)
	for _, v := range vaults {
		totalExec += v.Tracker.TotalExecuted
		totalBlock += v.Tracker.TotalBlocked
		if v.Tracker.CircuitOpen {
			trippedCount++
		}
	}

	sb.WriteString("# TavernSentinel — Composable AI Agent Firewall & Circuit Breaker\n\n")
	sb.WriteString("> **Capability-Safe On-Chain Guardrails for MCP Agents, Session Keys & Autonomous Treasuries on Gno.land.**  \n")
	sb.WriteString("> Import zero-dependency policy engine in 2 lines: `import \"gno.land/p/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/sentinel\"`\n\n")

	sb.WriteString("**Navigation:** [Overview Dashboard](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel) · [Full Incident & Hallucination Log](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel:incidents) · [Inspect Vault #1](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel:vault/1)\n\n")

	sb.WriteString("### Live Protocol Telemetry\n\n")
	sb.WriteString("| Metric | On-Chain Value | Security Status |\n")
	sb.WriteString("| :--- | :--- | :--- |\n")
	sb.WriteString("| **Protected AI Vaults** | `" + strconv.Itoa(len(vaults)) + "` | Active |\n")
	sb.WriteString("| **Verified Safe Executions** | `" + strconv.FormatInt(totalExec, 10) + "` | Deterministic Pass |\n")
	sb.WriteString("| **Intercepted Violations / Hallucinations** | `" + strconv.FormatInt(totalBlock, 10) + "` | Zero Funds Lost |\n")
	if trippedCount > 0 {
		sb.WriteString("| **Frozen Agents (Circuit Breaker OPEN)** | `" + strconv.FormatInt(trippedCount, 10) + "` | **ALERT: TRIPPED** |\n\n")
	} else {
		sb.WriteString("| **Frozen Agents (Circuit Breaker OPEN)** | `0` | All Circuits Healthy |\n\n")
	}

	sb.WriteString("### Protected Vaults Registry\n\n")
	sb.WriteString("| ID | Vault Name | Authorized Agent | Max Tx (`ugnot`) | Rolling Cap (`ugnot`) | Strikes | Circuit State |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")

	for _, v := range vaults {
		stateBadge := "CLOSED (SAFE)"
		if v.Tracker.CircuitOpen {
			stateBadge = "**OPEN (FROZEN)**"
		}
		sb.WriteString("| [#" + strconv.FormatInt(v.ID, 10) + "](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel:vault/" + strconv.FormatInt(v.ID, 10) + ") | " +
			v.Name + " | `" + shortAddr(v.Agent) + "` | `" +
			strconv.FormatInt(v.Policy.MaxSingleTxUgnot, 10) + "` | `" +
			strconv.FormatInt(v.Policy.WindowLimitUgnot, 10) + " / " + strconv.FormatInt(v.Policy.WindowBlocks, 10) + " blk` | `" +
			strconv.FormatInt(v.Tracker.ConsecutiveStrikes, 10) + "/" + strconv.FormatInt(v.Policy.MaxStrikes, 10) + "` | " +
			stateBadge + " |\n")
	}

	sb.WriteString("\n### Recent AI Agent Audit Trail\n\n")
	if len(auditLog) == 0 {
		sb.WriteString("_No agent transactions executed yet. Submit an intent via `ExecuteGuarded`._\n\n")
	} else {
		sb.WriteString("| # | Block | Vault | Target | Method | Amount (`ugnot`) | Verdict | Details |\n")
		sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
		start := len(auditLog) - 8
		if start < 0 {
			start = 0
		}
		for i := len(auditLog) - 1; i >= start; i-- {
			inc := auditLog[i]
			sb.WriteString("| `" + strconv.FormatInt(inc.ID, 10) + "` | `" +
				strconv.FormatInt(inc.Height, 10) + "` | [#" + strconv.FormatInt(inc.VaultID, 10) + "](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel:vault/" + strconv.FormatInt(inc.VaultID, 10) + ") | `" +
				inc.Target + "` | `" + inc.Method + "` | `" +
				strconv.FormatInt(inc.AmountUgnot, 10) + "` | **" + string(inc.Verdict) + "** | " +
				inc.Reason + " |\n")
		}
	}

	sb.WriteString("\n---\n")
	sb.WriteString("### 2-Line Composability for Gno Developers\n\n")
	sb.WriteString("```go\n")
	sb.WriteString("import \"gno.land/p/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/sentinel\"\n\n")
	sb.WriteString("nextTracker, decision := sentinel.ApplyIntent(policy, tracker, intent)\n")
	sb.WriteString("```\n")
	return sb.String()
}

func renderVaultDetail(vaultID int64) string {
	var target *Vault
	for _, v := range vaults {
		if v.ID == vaultID {
			target = v
			break
		}
	}
	if target == nil {
		return "# Vault Not Found\n\nReturn to [Overview Dashboard](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel)"
	}

	var sb strings.Builder
	sb.WriteString("# Vault #" + strconv.FormatInt(target.ID, 10) + ": " + target.Name + "\n\n")
	sb.WriteString("[← Back to Dashboard](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel) · [View All Incidents](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel:incidents)\n\n")

	if target.Tracker.CircuitOpen {
		sb.WriteString("> **ALERT — CIRCUIT BREAKER IS OPEN (AGENT FROZEN)**  \n")
		sb.WriteString("> Consecutive policy violations reached `" + strconv.FormatInt(target.Policy.MaxStrikes, 10) + "`. All further calls from `" + string(target.Agent) + "` are deterministically blocked until Owner `" + string(target.Owner) + "` calls `ResetCircuitBreaker`.\n\n")
	}

	sb.WriteString("### Vault Configuration & Guardrails\n\n")
	sb.WriteString("| Parameter | Value |\n")
	sb.WriteString("| :--- | :--- |\n")
	sb.WriteString("| **Owner Address** | `" + string(target.Owner) + "` |\n")
	sb.WriteString("| **Authorized AI Agent** | `" + string(target.Agent) + "` |\n")
	sb.WriteString("| **Locked Vault Balance** | `" + strconv.FormatInt(target.DepositUgnot, 10) + " ugnot` |\n")
	sb.WriteString("| **Max Single Transaction** | `" + strconv.FormatInt(target.Policy.MaxSingleTxUgnot, 10) + " ugnot` |\n")
	sb.WriteString("| **Rolling Window Cap** | `" + strconv.FormatInt(target.Policy.WindowLimitUgnot, 10) + " ugnot` per `" + strconv.FormatInt(target.Policy.WindowBlocks, 10) + "` blocks |\n")
	sb.WriteString("| **Spent in Current Window** | `" + strconv.FormatInt(target.Tracker.WindowSpentUgnot, 10) + " ugnot` |\n")
	sb.WriteString("| **Cooldown Between Calls** | `" + strconv.FormatInt(target.Policy.MinCooldownBlocks, 10) + "` block(s) |\n")
	sb.WriteString("| **Circuit Breaker Threshold** | `" + strconv.FormatInt(target.Tracker.ConsecutiveStrikes, 10) + " / " + strconv.FormatInt(target.Policy.MaxStrikes, 10) + "` strikes |\n")
	sb.WriteString("| **Whitelisted Targets** | `" + strings.Join(target.Policy.AllowedTargets, ", ") + "` |\n")
	sb.WriteString("| **Whitelisted Methods** | `" + strings.Join(target.Policy.AllowedMethods, ", ") + "` |\n")

	return sb.String()
}

func renderIncidentsPage() string {
	var sb strings.Builder
	sb.WriteString("# TavernSentinel — Immutable AI Audit & Hallucination Log\n\n")
	sb.WriteString("[← Back to Dashboard](/r/g148uy05etg6p3p4nekr53uf66e53z040ztch3dd/v3/sentinel)\n\n")

	if len(auditLog) == 0 {
		sb.WriteString("_Audit log is currently clean._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Block | Vault | Agent | Auth Mode | Target | Method | Amount | Verdict | Reason |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(auditLog) - 1; i >= 0; i-- {
		inc := auditLog[i]
		authMode := "Master Key"
		if inc.ViaSession {
			authMode = "Session Key"
		}
		sb.WriteString("| `" + strconv.FormatInt(inc.ID, 10) + "` | `" +
			strconv.FormatInt(inc.Height, 10) + "` | `" + inc.VaultName + "` | `" +
			shortAddr(inc.Agent) + "` | `" + authMode + "` | `" + inc.Target + "` | `" + inc.Method + "` | `" +
			strconv.FormatInt(inc.AmountUgnot, 10) + "` | **" + string(inc.Verdict) + "** | " +
			inc.Reason + " |\n")
	}
	return sb.String()
}

func mustGetVault(id int64) *Vault {
	for _, v := range vaults {
		if v.ID == id {
			return v
		}
	}
	panic("TavernSentinel: vault ID not found")
}

func splitCSV(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	var out []string
	for _, p := range parts {
		trimmed := strings.TrimSpace(p)
		if trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
