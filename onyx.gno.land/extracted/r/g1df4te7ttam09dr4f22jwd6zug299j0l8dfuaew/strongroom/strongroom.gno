// Package strongroom hosts multisig treasuries ("safes") on Gno.land.
//
// Each safe gets its own chain address, the sub-realm identity
// cur.Sub("safe/<id>"), so its GNOT is real bank balance: deposit with a
// plain wallet send to SafeAddress(id), and see it in any explorer. Only an
// executed transfer proposal can move it out.
//
// Safes can also govern other realms: an approved action proposal is
// redeemed by its target realm calling Consume, so any realm can hand its
// admin functions to a k-of-n safe with one line. See r/.../taproom.
package strongroom

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom/multisig"
	"gno.land/p/nt/avl/v0"
)

const pkgPath = "gno.land/r/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom"

type safe struct {
	id      uint64
	name    string
	creator address
	created int64
	ms      *multisig.Safe
}

var (
	safes   avl.Tree // padded id -> *safe
	byOwner avl.Tree // owner address -> []uint64 (safes they ever belonged to)
	nextID  uint64
)

// CreateSafe opens a new safe. owners is a comma-separated address list;
// the caller does not have to be one of them. delay is the timelock in
// seconds applied to every proposal once approved.
func CreateSafe(cur realm, name, owners string, threshold int, delay int64) uint64 {
	assertCurrent(cur)
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 64 {
		panic("strongroom: name must be 1-64 characters")
	}
	list := parseOwners(owners)
	ms, err := multisig.New(list, threshold, delay)
	check(err)

	nextID++
	s := &safe{id: nextID, name: name, creator: cur.Previous().Address(), created: now(), ms: ms}
	safes.Set(key(s.id), s)
	for _, o := range list {
		indexOwner(o, s.id)
	}
	chain.Emit("SafeCreated", "safe", s.idStr(), "address", SafeAddress(s.id).String())
	return s.id
}

// ---- proposals: every Propose* auto-approves for the caller ----

func ProposeTransfer(cur realm, safeID uint64, to address, amount int64, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeTransfer(cur.Previous().Address(), to, amount, memo, now())
	return s.emitProposed(p, err)
}

func ProposeAddOwner(cur realm, safeID uint64, owner address, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeAddOwner(cur.Previous().Address(), owner, memo, now())
	return s.emitProposed(p, err)
}

func ProposeRemoveOwner(cur realm, safeID uint64, owner address, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeRemoveOwner(cur.Previous().Address(), owner, memo, now())
	return s.emitProposed(p, err)
}

func ProposeThreshold(cur realm, safeID uint64, threshold int64, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeThreshold(cur.Previous().Address(), threshold, memo, now())
	return s.emitProposed(p, err)
}

func ProposeDelay(cur realm, safeID uint64, seconds int64, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeDelay(cur.Previous().Address(), seconds, memo, now())
	return s.emitProposed(p, err)
}

// ProposeAllowance lets transfers of up to amount ugnot per period seconds
// skip the timelock (they still need the approval threshold).
func ProposeAllowance(cur realm, safeID uint64, amount, period int64, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeAllowance(cur.Previous().Address(), amount, period, memo, now())
	return s.emitProposed(p, err)
}

// ProposeAction authorizes the realm at target to run action(arg) once.
func ProposeAction(cur realm, safeID uint64, target, action, arg, memo string) uint64 {
	assertCurrent(cur)
	s := mustSafe(safeID)
	p, err := s.ms.ProposeAction(cur.Previous().Address(), target, action, arg, memo, now())
	return s.emitProposed(p, err)
}

// ---- voting ----

func Approve(cur realm, safeID, proposalID uint64) {
	assertCurrent(cur)
	s := mustSafe(safeID)
	_, err := s.ms.Approve(cur.Previous().Address(), proposalID, now())
	check(err)
	s.emit("Approved", proposalID)
}

func Revoke(cur realm, safeID, proposalID uint64) {
	assertCurrent(cur)
	s := mustSafe(safeID)
	_, err := s.ms.Revoke(cur.Previous().Address(), proposalID, now())
	check(err)
	s.emit("Revoked", proposalID)
}

func Reject(cur realm, safeID, proposalID uint64) {
	assertCurrent(cur)
	s := mustSafe(safeID)
	_, err := s.ms.Reject(cur.Previous().Address(), proposalID, now())
	check(err)
	s.emit("Rejected", proposalID)
}

func Cancel(cur realm, safeID, proposalID uint64) {
	assertCurrent(cur)
	s := mustSafe(safeID)
	_, err := s.ms.Cancel(cur.Previous().Address(), proposalID, now())
	check(err)
	s.emit("Cancelled", proposalID)
}

// Execute runs an approved proposal once its timelock has passed (or, for
// a transfer, right away if it fits the safe's allowance). Any owner may
// call it.
func Execute(cur realm, safeID, proposalID uint64) {
	assertCurrent(cur)
	s := mustSafe(safeID)
	if p, ok := s.ms.Proposal(proposalID); ok && p.Kind == multisig.KindTransfer {
		// Fail with a clear message before touching state.
		if bal := Balance(safeID); bal < p.Amount {
			panic("strongroom: safe balance " + strconv.FormatInt(bal, 10) + "ugnot is below " + strconv.FormatInt(p.Amount, 10) + "ugnot")
		}
	}
	p, err := s.ms.Execute(cur.Previous().Address(), proposalID, now())
	check(err)
	if p.Kind == multisig.KindTransfer {
		sub := cur.Sub(subpath(safeID))
		if sub.Address() != SafeAddress(safeID) {
			panic("strongroom: deployed at an unexpected path; balances would not match")
		}
		b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
		b.SendCoins(sub.Address(), p.To, chain.NewCoins(chain.NewCoin("ugnot", p.Amount)))
	}
	if p.Kind == multisig.KindAddOwner {
		indexOwner(p.To, safeID)
	}
	s.emit("Executed", proposalID)
}

// Consume is how a governed realm redeems an approved action proposal.
// The caller's realm path must equal the proposal's target, so a realm can
// only ever spend authorizations made out to itself. Returns the proposal
// argument.
//
//	func SetPrice(cur realm, proposalID uint64) {
//	    arg := strongroom.Consume(cross(cur), safeID, proposalID, "set-price")
//	    ...
//	}
func Consume(cur realm, safeID, proposalID uint64, action string) string {
	assertCurrent(cur)
	caller := cur.Previous()
	if caller.IsUser() || caller.PkgPath() == "" {
		panic("strongroom: Consume must be called by the target realm")
	}
	s := mustSafe(safeID)
	p, err := s.ms.ConsumeAction(caller.PkgPath(), proposalID, action, now())
	check(err)
	s.emit("Consumed", proposalID)
	return p.Arg
}

// ---- reads ----

// SafeAddress is the chain address holding a safe's funds. Send GNOT here
// to deposit.
func SafeAddress(safeID uint64) address {
	return chain.DerivePkgSubAddr(pkgPath, subpath(safeID))
}

func Balance(safeID uint64) int64 {
	return banker.NewReadonlyBanker().GetCoin(SafeAddress(safeID), "ugnot")
}

func SafeCount() uint64 { return nextID }

// ---- helpers ----

func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("strongroom: spoofed realm")
	}
}

func mustSafe(id uint64) *safe {
	v := safes.Get(key(id))
	ok := v != nil
	if !ok {
		panic("strongroom: safe " + strconv.FormatUint(id, 10) + " not found")
	}
	return v.(*safe)
}

func (s *safe) idStr() string { return strconv.FormatUint(s.id, 10) }

func (s *safe) emitProposed(p *multisig.Proposal, err error) uint64 {
	check(err)
	s.emit("Proposed", p.ID)
	return p.ID
}

func (s *safe) emit(event string, proposalID uint64) {
	chain.Emit(event, "safe", s.idStr(), "proposal", strconv.FormatUint(proposalID, 10))
}

func indexOwner(o address, id uint64) {
	var ids []uint64
	if v := byOwner.Get(o.String()); v != nil {
		ids = v.([]uint64)
		for _, x := range ids {
			if x == id {
				return
			}
		}
	}
	byOwner.Set(o.String(), append(ids, id))
}

func parseOwners(csv string) []address {
	var out []address
	for _, part := range strings.Split(csv, ",") {
		if part = strings.TrimSpace(part); part != "" {
			out = append(out, address(part))
		}
	}
	return out
}

func subpath(id uint64) string { return "safe/" + strconv.FormatUint(id, 10) }

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func now() int64 { return time.Now().Unix() }

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}
