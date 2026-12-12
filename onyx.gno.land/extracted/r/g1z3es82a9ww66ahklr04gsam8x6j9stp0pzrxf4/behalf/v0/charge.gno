package behalf

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/policy/v0"
)

const chargeWindow = 3600

// chargeSigned reports whether the tx is signed by g's agent: a session grant's
// session key signing for the owner, or an account grant's agent itself.
func chargeSigned(g *Grant) bool {
	pk, sess := isSession()
	origin := unsafe.OriginCaller()
	if g.KeyType == "session" {
		return sess && pk == g.Agent && origin == g.Owner
	}
	return !sess && origin == g.Agent
}

// inCharge reports whether g's rules let payee pull via Charge. Narrow keeps
// every child's charge list within its parent's, so the leaf check covers
// ancestors.
func inCharge(g *Grant, payee string) bool {
	for _, p := range g.Rules.Charge {
		if p == payee {
			return true
		}
	}
	return false
}

// nextChargeID returns the next charge-<n> paymentID unused under root.
func nextChargeID(root *Grant) string {
	for {
		root.ChargeSeq++
		id := "charge-" + strconv.FormatUint(root.ChargeSeq, 10)
		pk := payKey(root.ID, id)
		if !holds.Has(pk) && !pre.Has(pk) {
			return id
		}
	}
}

// Charge is called by payee realms, not by users: a realm listed in the
// grant's charge rule calls it during a tx signed by the grant's agent to take
// amount from grant gid in one step; the calling realm is the payee. Direct
// calls from a user or MsgRun are refused with "unauthorized". Returns
// "ok:<holdKey>" with funds already paid, "needs_approval:<taskID>" or a reason.
// After approval the agent completes it with Authorize on the returned task's
// paymentID and the realm captures.
func Charge(cur realm, gid uint64, amount int64, ref string) string {
	prev := cur.Previous()
	payee := prev.PkgPath()
	if prev.IsUser() || !strings.HasPrefix(payee, "gno.land/r/") {
		return reasonUnauth
	}
	leaf := getGrant(gid)
	if leaf == nil {
		return reasonNotFound
	}
	if !chargeSigned(leaf) {
		return reasonUnauth
	}
	if ap2Bound(leaf) {
		return reasonNeedsAP2
	}
	if !inCharge(leaf, payee) {
		appendLog(leaf.ID, "denied", reasonUnauth, payee, amount, "")
		return reasonUnauth
	}
	checkRef(ref)
	if len(payee) > maxPayeeLen || !policy.ValidPayee(payee) {
		panic("behalf: invalid payee")
	}
	now := time.Now().Unix()
	r := placeHold(cur, leaf, payee, amount, nextChargeID(mustGrant(leaf.Root)), now+chargeWindow, ref, now)
	if !strings.HasPrefix(r, "ok:") {
		return r
	}
	payOut(cur, getHold(r[3:]))
	return r
}
