package ward

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// CreateVault creates a new Ward treasury vault owned by the calling address.
func CreateVault(cur realm, label string) uint64 {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("ward: invalid caller address")
	}
	cleanLabel := validateText(label, maxLabelLen, false, "label")
	nowUnix := time.Now().Unix()

	nextVaultID++
	id := nextVaultID
	v := &Vault{
		id:        id,
		owner:     caller,
		label:     cleanLabel,
		balance:   0,
		frozen:    false,
		createdAt: nowUnix,
	}
	vaults.Set(keyU64(id), v)

	recordAudit(id, 0, caller, cur.Previous().PkgPath(), "CreateVault", OutcomeGranted, 0, "vault created: "+cleanLabel, nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultCreated",
		"vaultID", strconv.FormatUint(id, 10),
		"owner", caller.String(),
		"label", cleanLabel,
	)
	return id
}

// Deposit credits ugnot sent with a direct EOA MsgCall to the specified vault.
// Enforces cur.Previous().IsUserCall() per Gno interrealm v2 payment-guard rules
// (rejecting ephemeral MsgRun wrappers that could intercept OriginSend).
func Deposit(cur realm, vaultID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("ward: Deposit requires direct EOA MsgCall")
	}
	v := mustVault(vaultID)

	sentCoins := unsafe.OriginSend()
	if len(sentCoins) != 1 || sentCoins[0].Denom != "ugnot" || sentCoins[0].Amount <= 0 {
		panic("ward: Deposit requires sending strictly positive ugnot only")
	}
	amount := sentCoins[0].Amount
	if v.balance > maxInt64-amount {
		panic("ward: vault balance overflow")
	}

	v.balance += amount
	caller := cur.Previous().Address()
	nowUnix := time.Now().Unix()

	recordAudit(v.id, 0, caller, "", "Deposit", OutcomeDeposited, amount, "credited ugnot to vault", nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultDeposited",
		"vaultID", strconv.FormatUint(v.id, 10),
		"from", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"newBalance", strconv.FormatInt(v.balance, 10),
	)
	return v.balance
}

// Withdraw returns escrowed ugnot from the vault to its owner.
// Follows Checks-Effects-Interactions before invoking Banker.SendCoins.
func Withdraw(cur realm, vaultID uint64, amount int64) {
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.owner {
		panic("ward: only vault owner can withdraw")
	}
	if amount <= 0 {
		panic("ward: withdraw amount must be positive")
	}
	if amount > v.balance {
		panic("ward: insufficient vault balance")
	}

	// Effects before external coin transfer.
	v.balance -= amount
	nowUnix := time.Now().Unix()
	recordAudit(v.id, 0, caller, cur.Previous().PkgPath(), "Withdraw", OutcomeWithdrawn, amount, "owner withdrawal", nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultWithdrawn",
		"vaultID", strconv.FormatUint(v.id, 10),
		"owner", v.owner.String(),
		"amount", strconv.FormatInt(amount, 10),
		"newBalance", strconv.FormatInt(v.balance, 10),
	)

	// Interaction.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), v.owner, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// EmergencyFreeze immediately halts ALL capability executions and sub-delegations
// across the entire vault hierarchy with a single transaction.
func EmergencyFreeze(cur realm, vaultID uint64, reason string) {
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.owner {
		panic("ward: only vault owner can freeze vault")
	}
	cleanReason := validateText(reason, maxReasonLen, false, "reason")

	v.frozen = true
	v.freezeReason = cleanReason
	nowUnix := time.Now().Unix()

	recordAudit(v.id, 0, caller, cur.Previous().PkgPath(), "EmergencyFreeze", OutcomeFrozen, 0, cleanReason, nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultFrozen",
		"vaultID", strconv.FormatUint(v.id, 10),
		"by", caller.String(),
		"reason", cleanReason,
	)
}

// Unfreeze lifts an emergency freeze on the vault.
func Unfreeze(cur realm, vaultID uint64) {
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.owner {
		panic("ward: only vault owner can unfreeze vault")
	}
	v.frozen = false
	v.freezeReason = ""
	nowUnix := time.Now().Unix()

	recordAudit(v.id, 0, caller, cur.Previous().PkgPath(), "Unfreeze", OutcomeUnfrozen, 0, "vault unfrozen by owner", nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultUnfrozen",
		"vaultID", strconv.FormatUint(v.id, 10),
		"by", caller.String(),
	)
}

// TransferVaultOwner rotates vault ownership (e.g., EOA -> DAO multisig) so key
// loss never permanently locks privileged vault controls.
func TransferVaultOwner(cur realm, vaultID uint64, newOwner address) {
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	if caller != v.owner {
		panic("ward: only vault owner can transfer ownership")
	}
	if !newOwner.IsValid() || newOwner == v.owner {
		panic("ward: invalid newOwner address")
	}
	oldOwner := v.owner
	v.owner = newOwner
	nowUnix := time.Now().Unix()

	recordAudit(v.id, 0, caller, cur.Previous().PkgPath(), "TransferVaultOwner", OutcomeGranted, 0, "ownership transferred to "+newOwner.String(), nowUnix, runtime.ChainHeight())
	chain.Emit(
		"VaultOwnerTransferred",
		"vaultID", strconv.FormatUint(v.id, 10),
		"oldOwner", oldOwner.String(),
		"newOwner", newOwner.String(),
	)
}

// GetVault returns a read-only value copy of a vault (zero internal pointers leaked).
func GetVault(vaultID uint64) VaultSnapshot {
	v := mustVault(vaultID)
	return v.snapshot()
}

// VaultCount returns total vaults created.
func VaultCount() int {
	return vaults.Size()
}

// CapCount returns total capability nodes created.
func CapCount() int {
	return caps.Size()
}

// AuditCount returns total forensic audit events recorded.
func AuditCount() int {
	return audits.Size()
}

// ProtocolStats returns aggregate protocol counters as pure values:
// (vaultCount, capCount, totalAllowed, totalBlocked, totalVolumeUGNOT).
func ProtocolStats() (int, int, uint64, uint64, int64) {
	return vaults.Size(), caps.Size(), totalAllowedCount, totalBlockedCount, totalVolumeUGNOT
}
