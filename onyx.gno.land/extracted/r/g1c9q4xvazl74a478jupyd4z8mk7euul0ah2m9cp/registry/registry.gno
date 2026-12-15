// Package registry is IronSeal Layers 3 and 4: bonded proof-carrying
// seals, counterexample slashing, and storage-deposit sweeping.
//
// A seal binds a realm pkgpath to a source hash, a machine-checkable
// invariant, a bounded agent mandate, and a ugnot bond held by this
// realm. Registration is proof-carrying: the invariant must evaluate
// true against the seal's own fields or registration panics. If later
// state breaks the invariant, anyone may challenge; the registry
// re-evaluates deterministically and slashes the bond. No oracle, no
// trusted judge: the counterexample is the current state itself.
package registry

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1c9q4xvazl74a478jupyd4z8mk7euul0ah2m9cp/mandate"
	"gno.land/p/nt/avl/v0"
)

const (
	// MinBondUgnot is the smallest bond that may back a seal.
	MinBondUgnot int64 = 100000 // 0.1 GNOT
	// SweeperBountyBps is the sweeper's share of an expired seal's bond.
	SweeperBountyBps int64 = 1000 // 10%
	// ChallengerShareBps is the challenger's share of a slashed bond.
	// The rest stays in the registry as treasury.
	ChallengerShareBps int64 = 5000 // 50%
)

type Seal struct {
	id            int
	owner         address
	pkgPath       string
	sourceHash    string
	invariant     string
	invariantHash string
	bond          int64
	lease         *mandate.Lease
	createdAt     int64
	slashed       bool
	closed        bool
}

var (
	seals        avl.Tree // id -> *Seal
	byPkgPath    avl.Tree // pkgPath -> id (latest seal)
	counter      int
	totalBonded  int64
	totalSlashed int64
	sealCount    int
	lastActor    address
)

// Ping proves Interrealm v2 crossing and pure-package guard composition.
func Ping(cur realm) int {
	caller := mandate.RequireCurrentCaller(0, cur)
	sealCount++
	lastActor = caller
	return sealCount
}

func now() int64 { return time.Now().Unix() }

func getSeal(id int) *Seal {
	v := seals.Get(strconv.Itoa(id))
	mandate.Require(v != nil, "seal not found")
	return v.(*Seal)
}

// evalInvariant evaluates the tiny deterministic predicate language.
// Supported forms, checked against current seal state:
//
//	agent==owner            maxCalls<=N        bond>=N
//	used<=maxCalls          expiry>created
//
// Unknown predicates are refused, never assumed true.
func evalInvariant(s *Seal) bool {
	inv := s.invariant
	switch {
	case inv == "agent==owner":
		return s.lease.Mandate().Agent() == s.owner
	case inv == "used<=maxCalls":
		return s.lease.Used() <= s.lease.Mandate().MaxCalls()
	case inv == "expiry>created":
		return s.lease.Mandate().ExpiresAt() > s.createdAt
	case strings.HasPrefix(inv, "maxCalls<="):
		n, err := strconv.Atoi(strings.TrimPrefix(inv, "maxCalls<="))
		mandate.Require(err == nil && n > 0, "bad invariant bound")
		return s.lease.Mandate().MaxCalls() <= n
	case strings.HasPrefix(inv, "bond>="):
		n, err := strconv.ParseInt(strings.TrimPrefix(inv, "bond>="), 10, 64)
		mandate.Require(err == nil && n > 0, "bad invariant bound")
		return s.bond >= n
	default:
		panic("ironseal: unsupported invariant " + inv)
	}
}

// RegisterSeal creates a bonded seal. Send the bond with -send ugnot.
// Only a direct user call may pay, so OriginSend describes real receipt.
func RegisterSeal(cur realm, pkgPath, sourceHash, invariant string, agent address, maxCalls int, ttlSeconds int64) int {
	owner := mandate.RequireUserCaller(0, cur)
	mandate.Require(strings.HasPrefix(pkgPath, "gno.land/r/"), "seal target must be a realm pkgpath")
	mandate.Require(mandate.IsHash(sourceHash), "sourceHash must be hex sha256")
	mandate.Require(ttlSeconds > 0, "ttl must be positive")
	bond := unsafe.OriginSend().AmountOf("ugnot")
	mandate.Require(bond >= MinBondUgnot, "bond below minimum")

	created := now()
	lease := mandate.NewLease(mandate.NewMandate(agent, pkgPath, maxCalls, created+ttlSeconds))
	seal := &Seal{
		id: counter + 1, owner: owner, pkgPath: pkgPath, sourceHash: sourceHash,
		invariant: invariant, invariantHash: mandate.HashText(invariant),
		bond: bond, lease: lease, createdAt: created,
	}
	// Proof-carrying gate: a seal whose invariant is already false
	// never enters state, and the panic reverts the bond transfer.
	mandate.Require(evalInvariant(seal), "invariant false at registration")

	counter++
	seals.Set(strconv.Itoa(seal.id), seal)
	byPkgPath.Set(pkgPath, seal.id)
	totalBonded += bond
	lastActor = owner
	chain.Emit("SealRegistered", "id", strconv.Itoa(seal.id), "pkgPath", pkgPath, "owner", owner.String())
	return seal.id
}

// GuardedCall consumes one call from a seal's lease. The caller must be
// the mandated agent, derived from the live frame, never an argument.
func GuardedCall(cur realm, id int) int {
	caller := mandate.RequireCurrentCaller(0, cur)
	seal := getSeal(id)
	mandate.Require(!seal.closed && !seal.slashed, "seal closed")
	remaining := seal.lease.Consume(caller, seal.pkgPath, now())
	lastActor = caller
	chain.Emit("GuardedCall", "id", strconv.Itoa(id), "agent", caller.String(), "remaining", strconv.Itoa(remaining))
	return remaining
}

// ExtendCalls lets the owner raise a lease budget. It can break a
// maxCalls invariant, which is exactly what Challenge slashes.
func ExtendCalls(cur realm, id int, extra int) int {
	caller := mandate.RequireCurrentCaller(0, cur)
	seal := getSeal(id)
	mandate.Require(caller == seal.owner, "only owner may extend")
	mandate.Require(extra > 0, "extra must be positive")
	mandate.Require(!seal.closed && !seal.slashed, "seal closed")
	return seal.lease.Extend(extra)
}

func sendBond(cur realm, to address, amount int64) {
	mandate.RequireCurrentCaller(0, cur)
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// Challenge presents the counterexample: current state violating the
// seal's invariant. Deterministic re-evaluation decides. A false
// challenge panics and changes nothing; a true one slashes the bond,
// half to the challenger, half retained as treasury.
func Challenge(cur realm, id int) int64 {
	challenger := mandate.RequireCurrentCaller(0, cur)
	seal := getSeal(id)
	mandate.Require(!seal.closed && !seal.slashed, "seal closed")
	mandate.Require(!evalInvariant(seal), "invariant holds, challenge refused")
	seal.slashed = true
	seal.closed = true
	seal.lease.Revoke()
	share := seal.bond * ChallengerShareBps / 10000
	totalSlashed += seal.bond
	totalBonded -= seal.bond
	bond := seal.bond
	seal.bond = 0
	sendBond(cur, challenger, share)
	chain.Emit("SealSlashed", "id", strconv.Itoa(id), "challenger", challenger.String(), "bond", strconv.FormatInt(bond, 10))
	return share
}

// RevokeSeal lets the owner close a seal early and recover the bond.
func RevokeSeal(cur realm, id int) int64 {
	caller := mandate.RequireCurrentCaller(0, cur)
	seal := getSeal(id)
	mandate.Require(caller == seal.owner, "only owner may revoke")
	mandate.Require(!seal.closed, "seal closed")
	seal.closed = true
	seal.lease.Revoke()
	bond := seal.bond
	seal.bond = 0
	totalBonded -= bond
	sendBond(cur, seal.owner, bond)
	chain.Emit("SealRevoked", "id", strconv.Itoa(id))
	return bond
}

// SweepExpired prunes an expired seal. Anyone may sweep: deleting the
// state frees its storage deposit, which the chain refunds to the
// transaction caller, and the sweeper also earns a bounty share of the
// bond. The owner recovers the rest.
func SweepExpired(cur realm, id int) int64 {
	sweeper := mandate.RequireCurrentCaller(0, cur)
	seal := getSeal(id)
	mandate.Require(!seal.closed, "seal closed")
	mandate.Require(now() >= seal.lease.Mandate().ExpiresAt(), "seal not expired")
	bounty := seal.bond * SweeperBountyBps / 10000
	ownerShare := seal.bond - bounty
	totalBonded -= seal.bond
	seals.Remove(strconv.Itoa(id))
	if v := byPkgPath.Get(seal.pkgPath); v != nil && v.(int) == id {
		byPkgPath.Remove(seal.pkgPath)
	}
	sendBond(cur, sweeper, bounty)
	sendBond(cur, seal.owner, ownerShare)
	chain.Emit("SealSwept", "id", strconv.Itoa(id), "sweeper", sweeper.String(), "bounty", strconv.FormatInt(bounty, 10))
	return bounty
}

// SealStatus is the machine-readable contract for the MCP pre-flight
// firewall: STATUS|owner|expiryUnix|callsUsed|maxCalls|bondUgnot, or
// NONE when no live seal covers pkgPath. Fail-closed by construction.
func SealStatus(pkgPath string) string {
	v := byPkgPath.Get(pkgPath)
	if v == nil {
		return "NONE"
	}
	seal := getSeal(v.(int))
	status := seal.lease.StatusAt(now())
	if seal.slashed {
		status = "SLASHED"
	} else if seal.closed {
		status = "REVOKED"
	}
	m := seal.lease.Mandate()
	return status + "|" + seal.owner.String() + "|" +
		strconv.FormatInt(m.ExpiresAt(), 10) + "|" +
		strconv.Itoa(seal.lease.Used()) + "|" +
		strconv.Itoa(m.MaxCalls()) + "|" +
		strconv.FormatInt(seal.bond, 10)
}

// Totals exposes storage-conservation accounting for tests and Render:
// bonded ugnot held must equal the sum of live seal bonds.
func Totals() (int, int64, int64) {
	return counter, totalBonded, totalSlashed
}

// clean strips markdown-breaking characters from owner-supplied strings
// before they reach Render output.
func clean(s string) string {
	r := strings.NewReplacer("`", "", "|", "/", "\n", " ", "<", "", ">", "")
	return r.Replace(s)
}

func sealLabel(s *Seal) string {
	status := s.lease.StatusAt(now())
	if s.slashed {
		status = "SLASHED"
	} else if s.closed {
		status = "REVOKED"
	}
	m := s.lease.Mandate()
	return "## Seal #" + strconv.Itoa(s.id) + " — " + status + "\n\n" +
		"- **Realm:** `" + s.pkgPath + "`\n" +
		"- **Owner:** `" + s.owner.String() + "`\n" +
		"- **Agent:** `" + m.Agent().String() + "`\n" +
		"- **Source hash:** `" + s.sourceHash + "`\n" +
		"- **Invariant:** `" + s.invariant + "` (holds: " + strconv.FormatBool(evalInvariant(s)) + ")\n" +
		"- **Bond:** " + strconv.FormatInt(s.bond, 10) + "ugnot\n" +
		"- **Calls:** " + strconv.Itoa(s.lease.Used()) + "/" + strconv.Itoa(m.MaxCalls()) + "\n" +
		"- **Expires:** " + strconv.FormatInt(m.ExpiresAt(), 10) + "\n"
}

// Render is the Security Nutrition Label: every seal, its invariant,
// whether it still holds, bond, budget and expiry, readable by humans
// and agents before either trusts the realm.
func Render(path string) string {
	out := "# IronSeal Registry\n\n" +
		"Bounded-authority seals for AI agents on Gno.land. " +
		"A seal is a bond, a machine-checkable invariant, and a call budget. " +
		"Break the invariant and anyone can slash the bond.\n\n" +
		"- **Seals registered:** " + strconv.Itoa(counter) + "\n" +
		"- **Bonded:** " + strconv.FormatInt(totalBonded, 10) + "ugnot\n" +
		"- **Slashed:** " + strconv.FormatInt(totalSlashed, 10) + "ugnot\n" +
		"- **Pings:** " + strconv.Itoa(sealCount) + "\n\n"
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil {
			if v := seals.Get(strconv.Itoa(id)); v != nil {
				return out + sealLabel(v.(*Seal))
			}
		}
		return out + "Seal not found.\n"
	}
	seals.Iterate("", "", func(key string, value any) bool {
		out += sealLabel(value.(*Seal)) + "\n"
		return false
	})
	if counter == 0 {
		out += "No seals yet. Register one with RegisterSeal and a bond.\n"
	}
	return out
}
