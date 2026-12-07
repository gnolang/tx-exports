// Package vault implements the KithLock Social Recovery Smart Vault realm on Gno.land.
//
// Users can create vaults holding ugnot protected by an M-of-N guardian set and
// a security timelock powered by gno.land/p/kithlock/recovery.
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1c8y2h0yr8t7kau6kvwp6ct6ayc0edh4mcuwtlq/kithlock/recovery"
)

const denomUgnot = "ugnot"

// Vault represents a user-owned ugnot smart vault with social recovery.
type Vault struct {
	ID        uint64
	Label     string
	Policy    *recovery.Policy
	Balance   int64
	CreatedAt int64
}

var (
	vaults          []*Vault
	totalLocked     int64
	totalRecoveries int
)

func getVault(id uint64) *Vault {
	if id == 0 || int(id) > len(vaults) {
		panic("kithlock: vault not found")
	}
	return vaults[id-1]
}

func parseGuardiansCSV(csv string) []address {
	parts := strings.Split(csv, ",")
	out := make([]address, 0, len(parts))
	for _, p := range parts {
		trimmed := strings.TrimSpace(p)
		if trimmed == "" {
			continue
		}
		out = append(out, address(trimmed))
	}
	return out
}

// CreateVault creates a new KithLock social recovery vault.
// guardiansCSV is a comma-separated list of guardian g1... addresses.
// Any ugnot attached to the transaction is credited as the initial vault balance.
func CreateVault(cur realm, label string, guardiansCSV string, threshold int, timelockBlocks int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("kithlock: only direct user calls are allowed")
	}

	caller := cur.Previous().Address()
	guardians := parseGuardiansCSV(guardiansCSV)

	pol, err := recovery.NewPolicy(caller, guardians, threshold, timelockBlocks)
	if err != nil {
		panic(err.Error())
	}

	cleanLabel := strings.TrimSpace(label)
	if cleanLabel == "" {
		cleanLabel = "KithLock Vault"
	}
	if len(cleanLabel) > 64 {
		panic("kithlock: label too long (max 64 chars)")
	}

	var initialBalance int64
	sent := unsafe.OriginSend()
	if len(sent) > 0 {
		amt := sent.AmountOf(denomUgnot)
		if amt < 0 || len(sent) > 1 || (len(sent) == 1 && amt == 0) {
			panic("kithlock: only ugnot deposits are supported")
		}
		initialBalance = amt
	}

	newID := uint64(len(vaults) + 1)
	v := &Vault{
		ID:        newID,
		Label:     cleanLabel,
		Policy:    pol,
		Balance:   initialBalance,
		CreatedAt: runtime.ChainHeight(),
	}

	vaults = append(vaults, v)
	totalLocked += initialBalance
	return v.ID
}

// Deposit adds attached ugnot coins into the specified vault.
// Anyone can deposit into a vault.
func Deposit(cur realm, vaultID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("kithlock: only direct user calls are allowed")
	}

	v := getVault(vaultID)
	sent := unsafe.OriginSend()
	amt := sent.AmountOf(denomUgnot)
	if amt <= 0 || len(sent) != 1 {
		panic("kithlock: must attach positive ugnot amount only")
	}

	v.Balance += amt
	totalLocked += amt
	return v.Balance
}

// Withdraw transfers ugnot from the vault to the specified recipient.
// Only callable by the current vault owner.
func Withdraw(cur realm, vaultID uint64, to address, amount int64) int64 {
	caller := cur.Previous().Address()
	v := getVault(vaultID)

	if caller != v.Policy.Owner() {
		panic("kithlock: unauthorized, only vault owner can withdraw")
	}
	if !to.IsValid() {
		panic("kithlock: invalid recipient address")
	}
	if amount <= 0 {
		panic("kithlock: withdrawal amount must be positive")
	}
	if amount > v.Balance {
		panic("kithlock: insufficient vault balance")
	}

	// Checks-Effects-Interactions
	v.Balance -= amount
	totalLocked -= amount

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUgnot, amount)))
	return v.Balance
}

// AddGuardian adds a guardian to the vault (owner only, no active recovery).
func AddGuardian(cur realm, vaultID uint64, guardian address) {
	v := getVault(vaultID)
	if err := v.Policy.AddGuardian(cur.Previous().Address(), guardian); err != nil {
		panic(err.Error())
	}
}

// RemoveGuardian removes a guardian from the vault (owner only, no active recovery).
func RemoveGuardian(cur realm, vaultID uint64, guardian address) {
	v := getVault(vaultID)
	if err := v.Policy.RemoveGuardian(cur.Previous().Address(), guardian); err != nil {
		panic(err.Error())
	}
}

// SetThreshold updates the guardian quorum threshold (owner only, no active recovery).
func SetThreshold(cur realm, vaultID uint64, newThreshold int) {
	v := getVault(vaultID)
	if err := v.Policy.SetThreshold(cur.Previous().Address(), newThreshold); err != nil {
		panic(err.Error())
	}
}

// InitiateRecovery starts an ownership recovery proposal to newOwner (guardian only).
func InitiateRecovery(cur realm, vaultID uint64, newOwner address) {
	v := getVault(vaultID)
	if err := v.Policy.InitiateRecovery(cur.Previous().Address(), newOwner); err != nil {
		panic(err.Error())
	}
}

// ApproveRecovery adds a guardian's approval to the active recovery proposal.
func ApproveRecovery(cur realm, vaultID uint64) {
	v := getVault(vaultID)
	if err := v.Policy.ApproveRecovery(cur.Previous().Address()); err != nil {
		panic(err.Error())
	}
}

// CancelRecovery lets the current owner veto an active recovery proposal.
func CancelRecovery(cur realm, vaultID uint64) {
	v := getVault(vaultID)
	if err := v.Policy.CancelRecovery(cur.Previous().Address()); err != nil {
		panic(err.Error())
	}
}

// ExecuteRecovery finalizes ownership transfer once quorum and timelock are satisfied.
func ExecuteRecovery(cur realm, vaultID uint64) address {
	v := getVault(vaultID)
	newOwner, err := v.Policy.ExecuteRecovery(cur.Previous().Address())
	if err != nil {
		panic(err.Error())
	}
	totalRecoveries++
	return newOwner
}

// GetVaultCount returns total number of vaults created.
func GetVaultCount() uint64 {
	return uint64(len(vaults))
}

// GetVaultSummaryJSON returns a compact JSON representation of a vault for web clients.
func GetVaultSummaryJSON(vaultID uint64) string {
	v := getVault(vaultID)
	return vaultToJSON(v)
}

// GetVaultsForAddressJSON returns a JSON array of all vaults where addr is owner or guardian.
func GetVaultsForAddressJSON(addr address) string {
	var sb strings.Builder
	sb.WriteString("[")
	first := true
	for _, v := range vaults {
		if v.Policy.Owner() == addr || v.Policy.IsGuardian(addr) {
			if !first {
				sb.WriteString(",")
			}
			sb.WriteString(vaultToJSON(v))
			first = false
		}
	}
	sb.WriteString("]")
	return sb.String()
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	return s
}

func vaultToJSON(v *Vault) string {
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(v.ID, 10))
	sb.WriteString(`,"label":"`)
	sb.WriteString(escapeJSON(v.Label))
	sb.WriteString(`","owner":"`)
	sb.WriteString(v.Policy.Owner().String())
	sb.WriteString(`","balance":`)
	sb.WriteString(strconv.FormatInt(v.Balance, 10))
	sb.WriteString(`,"threshold":`)
	sb.WriteString(strconv.Itoa(v.Policy.Threshold()))
	sb.WriteString(`,"timelockBlocks":`)
	sb.WriteString(strconv.FormatInt(v.Policy.TimelockBlocks(), 10))
	sb.WriteString(`,"recoveryCount":`)
	sb.WriteString(strconv.Itoa(v.Policy.RecoveryCount()))
	sb.WriteString(`,"currentHeight":`)
	sb.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))

	sb.WriteString(`,"guardians":[`)
	gs := v.Policy.Guardians()
	for i, g := range gs {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`"`)
		sb.WriteString(g.String())
		sb.WriteString(`"`)
	}
	sb.WriteString(`]`)

	prop := v.Policy.ActiveProposal()
	if prop == nil {
		sb.WriteString(`,"activeProposal":null`)
	} else {
		sb.WriteString(`,"activeProposal":{"proposedOwner":"`)
		sb.WriteString(prop.ProposedOwner.String())
		sb.WriteString(`","initiatedBy":"`)
		sb.WriteString(prop.InitiatedBy.String())
		sb.WriteString(`","initiatedAt":`)
		sb.WriteString(strconv.FormatInt(prop.InitiatedAt, 10))
		sb.WriteString(`,"quorumMetAt":`)
		sb.WriteString(strconv.FormatInt(prop.QuorumMetAt, 10))
		sb.WriteString(`,"executeAfter":`)
		sb.WriteString(strconv.FormatInt(prop.ExecuteAfter, 10))
		sb.WriteString(`,"remainingBlocks":`)
		sb.WriteString(strconv.FormatInt(v.Policy.RemainingTimelockBlocks(), 10))
		sb.WriteString(`,"canExecute":`)
		if v.Policy.CanExecute() {
			sb.WriteString("true")
		} else {
			sb.WriteString("false")
		}
		sb.WriteString(`,"approvals":[`)
		for i, a := range prop.Approvals {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`"`)
			sb.WriteString(a.String())
			sb.WriteString(`"`)
		}
		sb.WriteString(`]}`)
	}

	sb.WriteString(`}`)
	return sb.String()
}

// Render renders a human-readable gnoweb Markdown interface for KithLock.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if strings.HasPrefix(path, "vault/") {
		idStr := strings.TrimPrefix(path, "vault/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 || int(id) > len(vaults) {
			return "# KithLock\n\nVault #" + idStr + " not found."
		}
		return renderVaultDetail(vaults[id-1])
	}

	var sb strings.Builder
	sb.WriteString("# KithLock — Social Recovery Smart Vaults\n\n")
	sb.WriteString("Never lose access to your on-chain funds. Protect your `ugnot` with an **M-of-N guardian set** and a **timelock security window**.\n\n")
	sb.WriteString("| Metric | Value |\n| --- | --- |\n")
	sb.WriteString("| Total Vaults | " + strconv.Itoa(len(vaults)) + " |\n")
	sb.WriteString("| Total Locked (`ugnot`) | " + strconv.FormatInt(totalLocked, 10) + " |\n")
	sb.WriteString("| Completed Recoveries | " + strconv.Itoa(totalRecoveries) + " |\n")
	sb.WriteString("| Current Block Height | " + strconv.FormatInt(runtime.ChainHeight(), 10) + " |\n\n")

	sb.WriteString("## Registered Vaults\n\n")
	if len(vaults) == 0 {
		sb.WriteString("_No vaults created yet. Call `CreateVault` to deploy your first protected vault._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Label | Owner | Balance (`ugnot`) | Quorum | Status |\n")
	sb.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, v := range vaults {
		idStr := strconv.FormatUint(v.ID, 10)
		status := "Protected"
		if prop := v.Policy.ActiveProposal(); prop != nil {
			if v.Policy.CanExecute() {
				status = "Ready to Execute"
			} else if prop.IsQuorumMet() {
				status = "Timelock (" + strconv.FormatInt(v.Policy.RemainingTimelockBlocks(), 10) + " blocks left)"
			} else {
				status = "Recovery Pending (" + strconv.Itoa(prop.ApprovalCount()) + "/" + strconv.Itoa(v.Policy.Threshold()) + ")"
			}
		}
		sb.WriteString("| [#" + idStr + "](:vault/" + idStr + ") | " + v.Label + " | `" + v.Policy.Owner().String() + "` | " + strconv.FormatInt(v.Balance, 10) + " | " + strconv.Itoa(v.Policy.Threshold()) + "/" + strconv.Itoa(len(v.Policy.Guardians())) + " | " + status + " |\n")
	}
	return sb.String()
}

func renderVaultDetail(v *Vault) string {
	var sb strings.Builder
	idStr := strconv.FormatUint(v.ID, 10)
	sb.WriteString("# KithLock Vault #" + idStr + " — " + v.Label + "\n\n")
	sb.WriteString("[← Back to all vaults](:)\n\n")
	sb.WriteString("- **Owner:** `" + v.Policy.Owner().String() + "`\n")
	sb.WriteString("- **Balance:** `" + strconv.FormatInt(v.Balance, 10) + " ugnot`\n")
	sb.WriteString("- **Quorum:** `" + strconv.Itoa(v.Policy.Threshold()) + " of " + strconv.Itoa(len(v.Policy.Guardians())) + "`\n")
	sb.WriteString("- **Timelock Window:** `" + strconv.FormatInt(v.Policy.TimelockBlocks(), 10) + " blocks`\n")
	sb.WriteString("- **Completed Recoveries:** `" + strconv.Itoa(v.Policy.RecoveryCount()) + "`\n\n")

	sb.WriteString("## Guardians\n\n")
	for i, g := range v.Policy.Guardians() {
		sb.WriteString(strconv.Itoa(i+1) + ". `" + g.String() + "`\n")
	}

	sb.WriteString("\n## Recovery Status\n\n")
	prop := v.Policy.ActiveProposal()
	if prop == nil {
		sb.WriteString("No active recovery proposal. Vault is operating normally.\n")
		return sb.String()
	}

	sb.WriteString("- **Proposed New Owner:** `" + prop.ProposedOwner.String() + "`\n")
	sb.WriteString("- **Initiated By:** `" + prop.InitiatedBy.String() + "` (block " + strconv.FormatInt(prop.InitiatedAt, 10) + ")\n")
	sb.WriteString("- **Approvals:** `" + strconv.Itoa(prop.ApprovalCount()) + " / " + strconv.Itoa(v.Policy.Threshold()) + "`\n")
	if prop.IsQuorumMet() {
		sb.WriteString("- **Executable At Block:** `" + strconv.FormatInt(prop.ExecuteAfter, 10) + "` (current: `" + strconv.FormatInt(runtime.ChainHeight(), 10) + "`)\n")
		if v.Policy.CanExecute() {
			sb.WriteString("- **State:** **READY TO EXECUTE** (`ExecuteRecovery(" + idStr + ")`)\n")
		} else {
			sb.WriteString("- **State:** **TIMELOCK ACTIVE** (" + strconv.FormatInt(v.Policy.RemainingTimelockBlocks(), 10) + " blocks remaining; owner may call `CancelRecovery`)\n")
		}
	} else {
		sb.WriteString("- **State:** Waiting for more guardian approvals\n")
	}
	return sb.String()
}
