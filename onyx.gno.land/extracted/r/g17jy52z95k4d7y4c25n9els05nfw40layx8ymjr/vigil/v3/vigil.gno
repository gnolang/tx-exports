// Package vigil is a non-custodial, zero-admin dead-man's switch and encrypted
// recovery capsule vault on Gno.land.
//
// Owners lock native GNOT with a heartbeat interval, a mandatory challengeable
// grace window, weighted beneficiaries (basis points summing to 10,000), an
// optional guardian veto, an optional permissionless keeper bounty, and an
// optional client-side encrypted recovery capsule.
//
// Storage-deposit economics: encrypted capsules are stored in a dedicated
// key-value tree so that when an heir calls PurgeCapsule after settlement (or
// when the owner withdraws and closes), deleting the capsule frees storage and
// refunds the storage deposit directly to the signer via the Gno VM.
package vigil

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/pulse"
)

const (
	denom         = "ugnot"
	maxTitleLen   = 64
	maxCapsuleLen = 2048
)

// VaultRecord holds one vault's switch state, accounting, and metadata.
// Encrypted capsule bytes are stored separately in the capsules tree so
// purging them cleanly frees their storage deposit.
type VaultRecord struct {
	ID               uint64
	Title            string
	Switch           *pulse.Switch
	Balance          int64
	TotalDeposited   int64
	CreatedAt        int64
	SettledAt        int64
	SettledBy        address
	KeeperBountyPaid int64
	HasCapsule       bool
	CapsuleBytes     int
	CapsulePurged    bool
	Tokens           []*TokenHolding
	ShardThreshold   int
	ShardsStored     int
	ShardsPurged     int
}

var (
	deployer address
	appURL   string

	nextID   seqid.ID
	vaults   = avl.NewTree() // seqid -> *VaultRecord
	capsules = avl.NewTree() // seqid -> string (client-side encrypted recovery payload)
	byOwner  = avl.NewTree() // owner + ":" + seqid -> nil
	byHeir   = avl.NewTree() // heir + ":" + seqid -> nil

	totalVaultsCreated uint64
	totalVaultsSettled uint64
	totalVaultsClosed  uint64
	totalValueLocked   int64
	totalDistributed   int64
	totalKeeperPaid    int64
	totalCheckIns      uint64
	totalVetoes        uint64
)

func init(cur realm) {
	if cur.Previous() != nil {
		deployer = cur.Previous().Address()
	}
}

// CreateVault opens a new dead-man's switch vault funded by the ugnot sent with the call.
//
//   - heirsSpec: comma-separated "g1...:bps" entries summing to 10000 (1..8 heirs).
//   - guardian: optional canonical g1... address that may extend GRACE once (empty disables).
//   - heartbeatSec: seconds of owner silence before Grace may be triggered (min 60).
//   - graceSec: mandatory public challenge window before execution (min 60).
//   - keeperBps: 0..500 bps (0%..5%) bounty paid to whoever calls Execute after expiry.
//   - title: short UTF-8 vault label (max 64 bytes).
//   - capsule: optional client-side encrypted recovery note (max 2048 bytes, printable ASCII/UTF-8).
func CreateVault(
	cur realm,
	heirsSpec string,
	guardian address,
	heartbeatSec int64,
	graceSec int64,
	keeperBps int64,
	title string,
	capsule string,
) uint64 {
	owner, sent := receivePayment(cur)
	now := time.Now().Unix()

	checkTitle(title)
	checkCapsule(capsule)

	heirs, err := pulse.ParseHeirsSpec(heirsSpec)
	if err != nil {
		panic(err.Error())
	}
	sw, err := pulse.NewSwitch(owner, guardian, heirs, heartbeatSec, graceSec, keeperBps, now)
	if err != nil {
		panic(err.Error())
	}

	id := nextID.Next()
	key := id.String()

	rec := &VaultRecord{
		ID:             uint64(id),
		Title:          title,
		Switch:         sw,
		Balance:        sent,
		TotalDeposited: sent,
		CreatedAt:      now,
		HasCapsule:     len(capsule) > 0,
		CapsuleBytes:   len(capsule),
	}

	vaults.Set(key, rec)
	if len(capsule) > 0 {
		capsules.Set(key, capsule)
	}
	byOwner.Set(owner.String()+":"+key, nil)
	for _, h := range heirs {
		byHeir.Set(h.Addr.String()+":"+key, nil)
	}

	totalVaultsCreated++
	totalValueLocked += sent

	chain.Emit("VaultCreated",
		"id", strconv.FormatUint(rec.ID, 10),
		"owner", owner.String(),
		"amount", strconv.FormatInt(sent, 10),
		"heartbeat_sec", strconv.FormatInt(heartbeatSec, 10),
		"grace_sec", strconv.FormatInt(graceSec, 10),
		"heirs", strconv.Itoa(len(heirs)),
		"keeper_bps", strconv.FormatInt(keeperBps, 10),
	)
	return rec.ID
}

// TopUp adds more ugnot to an existing active/silent/grace vault.
// If called by the vault owner, it also refreshes their heartbeat and aborts any active grace window.
func TopUp(cur realm, id uint64) {
	caller, sent := receivePayment(cur)
	rec := mustGet(id)
	now := time.Now().Unix()

	st := rec.Switch.StatusAt(now)
	if st == pulse.StatusSettled || st == pulse.StatusCanceled {
		panic("cannot top up a finished vault (status: " + st.String() + ")")
	}

	rec.Balance += sent
	rec.TotalDeposited += sent
	totalValueLocked += sent

	if caller == rec.Switch.Owner {
		aborted, err := rec.Switch.CheckIn(caller, now)
		if err != nil {
			panic(err.Error())
		}
		totalCheckIns++
		if aborted {
			totalVetoes++
		}
	}

	chain.Emit("VaultToppedUp",
		"id", strconv.FormatUint(rec.ID, 10),
		"sender", caller.String(),
		"amount", strconv.FormatInt(sent, 10),
		"balance", strconv.FormatInt(rec.Balance, 10),
	)
}

// CheckIn proves the owner is alive, resetting the heartbeat timer and
// immediately aborting any active grace period.
func CheckIn(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	aborted, err := rec.Switch.CheckIn(caller, now)
	if err != nil {
		panic(err.Error())
	}
	totalCheckIns++
	if aborted {
		totalVetoes++
	}

	chain.Emit("VaultCheckIn",
		"id", strconv.FormatUint(rec.ID, 10),
		"owner", caller.String(),
		"vetoed_grace", strconv.FormatBool(aborted),
		"next_deadline", strconv.FormatInt(rec.Switch.HeartbeatDeadline(), 10),
	)
}

// CheckInAll refreshes the heartbeat (and vetoes any active grace period) across
// ALL unfinished vaults owned by the caller in a single transaction.
// Returns the number of vaults refreshed.
func CheckInAll(cur realm) int {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	prefix := caller.String() + ":"

	refreshed := 0
	vetoed := 0
	byOwner.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		if !strings.HasPrefix(k, prefix) {
			return true
		}
		idKey := strings.TrimPrefix(k, prefix)
		v := vaults.Get(idKey)
		if v == nil {
			return false
		}
		rec := v.(*VaultRecord)
		st := rec.Switch.StatusAt(now)
		if st == pulse.StatusSettled || st == pulse.StatusCanceled {
			return false
		}
		aborted, err := rec.Switch.CheckIn(caller, now)
		if err != nil {
			return false
		}
		refreshed++
		totalCheckIns++
		if aborted {
			vetoed++
			totalVetoes++
		}
		return refreshed >= 50
	})

	if refreshed == 0 {
		panic("no active vaults owned by caller")
	}

	chain.Emit("VaultBatchCheckIn",
		"owner", caller.String(),
		"refreshed", strconv.Itoa(refreshed),
		"vetoed", strconv.Itoa(vetoed),
	)
	return refreshed
}

// UpdateHeirs rotates the vault's beneficiaries and basis-point weights without
// closing the vault. Only callable by the owner prior to settlement; also counts
// as a live CheckIn (vetoing any active grace window) and updates heir indexes atomically.
func UpdateHeirs(cur realm, id uint64, heirsSpec string) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	newHeirs, err := pulse.ParseHeirsSpec(heirsSpec)
	if err != nil {
		panic(err.Error())
	}
	for _, h := range newHeirs {
		if h.Addr == rec.Switch.Owner {
			panic("owner cannot be listed as their own heir")
		}
	}

	aborted, err := rec.Switch.CheckIn(caller, now)
	if err != nil {
		panic(err.Error())
	}
	totalCheckIns++
	if aborted {
		totalVetoes++
	}

	key := seqid.ID(id).String()
	for _, old := range rec.Switch.Heirs {
		byHeir.Remove(old.Addr.String() + ":" + key)
	}
	rec.Switch.Heirs = newHeirs
	for _, h := range newHeirs {
		byHeir.Set(h.Addr.String()+":"+key, nil)
	}

	chain.Emit("VaultHeirsUpdated",
		"id", strconv.FormatUint(rec.ID, 10),
		"owner", caller.String(),
		"heirs", strconv.Itoa(len(newHeirs)),
	)
}

// SetGuardian updates or disables (when guardian == "") the vault's guardian address.
// Owner only; refreshes the owner's heartbeat.
func SetGuardian(cur realm, id uint64, guardian address) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if guardian != "" {
		if err := pulse.ValidateCanonicalAddress(guardian); err != nil {
			panic("guardian: " + err.Error())
		}
		if guardian == rec.Switch.Owner {
			panic("guardian cannot be the same address as owner")
		}
	}

	aborted, err := rec.Switch.CheckIn(caller, now)
	if err != nil {
		panic(err.Error())
	}
	totalCheckIns++
	if aborted {
		totalVetoes++
	}
	rec.Switch.Guardian = guardian
	rec.Switch.GuardianUsed = false

	chain.Emit("VaultGuardianUpdated",
		"id", strconv.FormatUint(rec.ID, 10),
		"guardian", guardian.String(),
	)
}

// UpdateCapsule replaces or clears (when newCapsule == "") the encrypted recovery capsule.
// Clearing the capsule deletes the storage entry so the Gno VM refunds the storage deposit.
func UpdateCapsule(cur realm, id uint64, newCapsule string) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	checkCapsule(newCapsule)
	aborted, err := rec.Switch.CheckIn(caller, now)
	if err != nil {
		panic(err.Error())
	}
	totalCheckIns++
	if aborted {
		totalVetoes++
	}

	key := seqid.ID(id).String()
	if len(newCapsule) == 0 {
		capsules.Remove(key)
		rec.HasCapsule = false
		rec.CapsuleBytes = 0
		rec.CapsulePurged = true
	} else {
		capsules.Set(key, newCapsule)
		rec.HasCapsule = true
		rec.CapsuleBytes = len(newCapsule)
		rec.CapsulePurged = false
	}

	chain.Emit("VaultCapsuleUpdated",
		"id", strconv.FormatUint(rec.ID, 10),
		"bytes", strconv.Itoa(len(newCapsule)),
	)
}

// WithdrawAndClose lets the owner cancel the vault before execution,
// reclaiming 100% of the locked GNOT and freeing any stored capsule deposit.
func WithdrawAndClose(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()

	if err := rec.Switch.Cancel(caller); err != nil {
		panic(err.Error())
	}

	refund := rec.Balance
	rec.Balance = 0
	totalValueLocked -= refund
	totalVaultsClosed++

	key := seqid.ID(id).String()
	if rec.HasCapsule {
		capsules.Remove(key)
		rec.HasCapsule = false
		rec.CapsulePurged = true
	}
	purgeAllShards(rec)

	pay(cur, caller, refund)
	refundAllTokens(0, cur, rec, caller)

	chain.Emit("VaultClosed",
		"id", strconv.FormatUint(rec.ID, 10),
		"owner", caller.String(),
		"refunded", strconv.FormatInt(refund, 10),
	)
}

// TriggerGrace opens the mandatory challenge window once HeartbeatSec has elapsed.
// Permissionless: any heir, keeper, or observer may call it.
func TriggerGrace(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if err := rec.Switch.TriggerGrace(caller, now); err != nil {
		panic(err.Error())
	}

	chain.Emit("VaultGraceStarted",
		"id", strconv.FormatUint(rec.ID, 10),
		"triggered_by", caller.String(),
		"grace_deadline", strconv.FormatInt(rec.Switch.GraceDeadline(), 10),
	)
}

// GuardianExtend allows the vault's designated guardian to double the active grace period once.
func GuardianExtend(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if err := rec.Switch.GuardianExtend(caller, now); err != nil {
		panic(err.Error())
	}

	chain.Emit("VaultGuardianExtended",
		"id", strconv.FormatUint(rec.ID, 10),
		"guardian", caller.String(),
		"new_grace_deadline", strconv.FormatInt(rec.Switch.GraceDeadline(), 10),
	)
}

// Execute settles an EXECUTABLE vault permissionlessly, paying the keeper bounty
// to the caller and distributing 100% of the remaining ugnot to heirs with zero dust.
func Execute(cur realm, id uint64) {
	rec := mustGet(id)
	keeper := cur.Previous().Address()
	now := time.Now().Unix()

	bal := rec.Balance
	plan, err := rec.Switch.Execute(keeper, bal, now)
	if err != nil {
		panic(err.Error())
	}

	rec.Balance = 0
	rec.SettledAt = now
	rec.SettledBy = keeper
	rec.KeeperBountyPaid = plan.KeeperBounty

	totalValueLocked -= bal
	totalDistributed += bal
	totalKeeperPaid += plan.KeeperBounty
	totalVaultsSettled++

	if plan.KeeperBounty > 0 {
		pay(cur, keeper, plan.KeeperBounty)
	}
	for _, p := range plan.HeirPayouts {
		if p.Amount > 0 {
			pay(cur, p.To, p.Amount)
		}
	}
	settleAllTokens(0, cur, rec, keeper)

	chain.Emit("VaultExecuted",
		"id", strconv.FormatUint(rec.ID, 10),
		"keeper", keeper.String(),
		"keeper_bounty", strconv.FormatInt(plan.KeeperBounty, 10),
		"total_settled", strconv.FormatInt(bal, 10),
	)
}

// PurgeCapsule deletes the encrypted recovery capsule after a vault has settled.
// Only a designated heir may purge it after decrypting it locally; deleting the
// storage bytes triggers the Gno VM to refund the locked storage deposit to the heir.
func PurgeCapsule(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()

	if !rec.Switch.Settled {
		panic("capsule can only be purged by an heir after vault settlement")
	}
	if !rec.Switch.IsHeir(caller) {
		panic("only a vault heir can purge the settled recovery capsule")
	}
	if !rec.HasCapsule {
		panic("vault has no stored capsule to purge")
	}

	key := seqid.ID(id).String()
	capsules.Remove(key)
	rec.HasCapsule = false
	rec.CapsulePurged = true

	chain.Emit("VaultCapsulePurged",
		"id", strconv.FormatUint(rec.ID, 10),
		"heir", caller.String(),
		"freed_bytes", strconv.Itoa(rec.CapsuleBytes),
	)
}

// GetCapsule returns the stored ciphertext for a vault (empty string if none or purged).
func GetCapsule(id uint64) string {
	v := capsules.Get(seqid.ID(id).String())
	if v == nil {
		return ""
	}
	return v.(string)
}

// VaultStatus returns the current lifecycle status string for vault id.
func VaultStatus(id uint64) string {
	rec := mustGet(id)
	return rec.Switch.StatusAt(time.Now().Unix()).String()
}

// SetAppURL sets the live web app link displayed on gnoweb. Deployer only.
func SetAppURL(cur realm, url string) {
	if cur.Previous().Address() != deployer {
		panic("deployer only")
	}
	if !strings.HasPrefix(url, "https://") || len(url) > 200 || strings.ContainsAny(url, " ()[]<>\"'\n\r\t") {
		panic("invalid https url")
	}
	appURL = url
}

// receivePayment enforces direct user calls paired with OriginSend to prevent
// cross-realm coin-spoofing.
func receivePayment(cur realm) (address, int64) {
	if !cur.Previous().IsUserCall() {
		panic("funding must be called directly by a user (maketx call / wallet)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("attach positive ugnot (and only ugnot) to fund the vault")
	}
	return cur.Previous().Address(), sent[0].Amount
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func get(id uint64) *VaultRecord {
	v := vaults.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*VaultRecord)
}

func mustGet(id uint64) *VaultRecord {
	rec := get(id)
	if rec == nil {
		panic("vault " + strconv.FormatUint(id, 10) + " not found")
	}
	return rec
}

func checkTitle(s string) {
	if len(s) == 0 || len(s) > maxTitleLen || !utf8.ValidString(s) {
		panic("title must be 1.." + strconv.Itoa(maxTitleLen) + " bytes of valid UTF-8")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			panic("title must not contain control characters")
		}
	}
}

func checkCapsule(s string) {
	if len(s) > maxCapsuleLen || !utf8.ValidString(s) {
		panic("capsule must be valid UTF-8 of at most " + strconv.Itoa(maxCapsuleLen) + " bytes")
	}
	for _, r := range s {
		if r < 0x20 && r != '\n' && r != '\t' {
			panic("capsule contains disallowed control characters")
		}
	}
}
