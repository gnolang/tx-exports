package behalf

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/policy/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v0"
)

// Hold reserves part of a root grant's deposit for one payee until it is
// captured, voided or reclaimed. It is stored under payKey(root, PaymentID)
// and is that paymentID's replay tombstone until gcSettled deletes it.
type Hold struct {
	GrantID   uint64 // leaf grant that authorized it
	Payee     string
	Amount    int64
	PaymentID string
	Deadline  int64
	Ref       string
	State     string // held | captured | voided | reclaimed
	At        int64  // authorization time; counters were applied at At
}

const (
	stateHeld      = "held"
	maxHoldWindow  = 24 * 3600
	maxIDLen       = 64
	maxPayeeLen    = 256
	reasonUnauth   = "unauthorized"
	reasonNotFound = "not_found"
	reasonBadState = "bad_state"
	reasonSettled  = "already_settled"
	reasonParent   = "exceeds_parent"
	reasonNotAP2   = "not_ap2"
	reasonInUse    = "mandate_in_use"
	reasonNeedsAP2 = "ap2_required"

	// settleGrace is how long a settled hold outlives its deadline; its
	// paymentID cannot be reused before then.
	settleGrace = 24 * 3600
	gcBatch     = 4 // settled holds deleted per placeHold
	// gcScan and apprScan are the holds and approval records examined per
	// placeHold, ~0.5M gas each: together they must keep a busy grant's
	// Authorize under the gas_budget.txtar caps.
	gcScan   = 8
	apprScan = 4
)

var (
	holds     avl.Tree // payKey -> *Hold
	holdCount uint64   // holds ever authorized
)

// payKey scopes a paymentID to its root grant: paymentIDs are unique per
// payer, not chain-wide. It is the hold id. paymentIDs contain no '/', so a
// root's keys are exactly the range [rootLo, rootHi).
func payKey(root uint64, paymentID string) string {
	return strconv.FormatUint(root, 10) + "/" + paymentID
}

func rootLo(root uint64) string { return strconv.FormatUint(root, 10) + "/" }
func rootHi(root uint64) string { return strconv.FormatUint(root, 10) + "0" } // '0' follows '/'

func getHold(key string) *Hold {
	v := holds.Get(key)
	if v == nil {
		return nil
	}
	return v.(*Hold)
}

// gcSettled deletes up to gcBatch of root's settled holds whose deadline is
// more than settleGrace past, examining at most gcScan holds from
// root.GCCursor, and with each its used approval record. Held holds are never
// deleted: they carry funds and counters.
func gcSettled(root *Grant, now int64) {
	dead, cursor := gcPass(&holds, root.ID, root.GCCursor, gcScan, func(v any) bool {
		h := v.(*Hold)
		return h.State != stateHeld && now >= h.Deadline+settleGrace
	})
	if root.GCCursor != cursor {
		root.GCCursor = cursor
	}
	for _, k := range dead {
		holds.Remove(k)
		pre.Remove(k)
	}
}

// gcPass examines at most scan entries of root's range in t and returns up
// to gcBatch keys whose value is dead, plus the cursor for the next pass. Keys
// sort by paymentID, not time, so the scan resumes at cursor and wraps around
// the range; a fixed start could stall behind live entries forever. The
// returned cursor is "" after a full pass.
func gcPass(t *avl.Tree, root uint64, cursor string, scan int, dead func(v any) bool) ([]string, string) {
	lo, hi := rootLo(root), rootHi(root)
	start := cursor
	if start < lo || start >= hi {
		start = lo
	}
	var out []string
	n := 0
	last := ""
	visit := func(k string, v any) bool {
		if dead(v) {
			out = append(out, k)
		}
		last = k
		n++
		return len(out) >= gcBatch || n >= scan
	}
	stopped := t.Iterate(start, hi, visit)
	if !stopped && start != lo {
		stopped = t.Iterate(lo, start, visit)
	}
	if stopped {
		return out, last + "\x00" // smallest key after last
	}
	return out, ""
}

// freeFunds is the part of a root deposit neither paid out nor held.
func freeFunds(root *Grant) int64 {
	return root.Deposit - root.Paid - root.Held
}

// validToken reports a non-empty string of at most maxIDLen bytes in
// [A-Za-z0-9_.:-]; such strings need no JSON escaping.
func validToken(s string) bool {
	if len(s) == 0 || len(s) > maxIDLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '.' || c == ':' || c == '-') {
			return false
		}
	}
	return true
}

func isRealmPayee(payee string) bool { return strings.HasPrefix(payee, "gno.land/r/") }

// isPayee reports whether the immediate caller is the payee: a realm payee must
// call from that realm (MsgRun and user calls are users), an address payee
// must be a user with that address.
func isPayee(cur realm, payee string) bool {
	prev := cur.Previous()
	if isRealmPayee(payee) {
		return !prev.IsUser() && prev.PkgPath() == payee
	}
	return prev.IsUser() && prev.Address().String() == payee
}

// ancestors returns g's parent chain up to and including the root.
func ancestors(g *Grant) []*Grant {
	var out []*Grant
	for g.Parent != 0 {
		g = mustGrant(g.Parent)
		out = append(out, g)
	}
	return out
}

func holdAttrs(h *Hold, leaf *Grant) []string {
	return []string{
		"hold", payKey(leaf.Root, h.PaymentID),
		"grant", strconv.FormatUint(h.GrantID, 10),
		"payee", h.Payee,
		"amount", strconv.FormatInt(h.Amount, 10),
		"paymentId", h.PaymentID,
		"agent", leaf.Agent.String(),
		"owner", leaf.Owner.String(),
	}
}

func deny(cur realm, leaf *Grant, payee string, amount int64, paymentID, reason string) string {
	chain.Emit("Denied",
		"grant", strconv.FormatUint(leaf.ID, 10),
		"payee", payee,
		"amount", strconv.FormatInt(amount, 10),
		"paymentId", paymentID,
		"agent", leaf.Agent.String(),
		"owner", leaf.Owner.String(),
		"reason", reason,
	)
	agents.Record(cross(cur), leaf.Agent.String(), "denied:"+reason, payee, amount)
	appendLog(leaf.ID, "denied", reason, payee, amount, paymentID)
	return reason
}

// Authorize lets grant gid's agent hold amount ugnot for payee until deadline.
// Returns "ok:<holdKey>", "needs_approval:<taskID>" or a reason code. Policy
// refusals never panic so their Denied record persists; malformed input panics.
// A grant under an AP2 mandate gets "ap2_required" (see BindAP2).
func Authorize(cur realm, gid uint64, payee string, amount int64, paymentID string, deadline int64, ref string) string {
	leaf, now, r := authCheck(cur, gid, payee, paymentID, deadline, ref)
	if leaf == nil {
		return r
	}
	if ap2Bound(leaf) {
		return reasonNeedsAP2
	}
	return placeHold(cur, leaf, payee, amount, paymentID, deadline, ref, now)
}

// ap2Bound reports whether g or an ancestor has an AP2 mandate: such grants
// spend only through AuthorizeAP2 on a bound leaf.
func ap2Bound(g *Grant) bool {
	if g.AP2Mandate != "" {
		return true
	}
	for _, a := range ancestors(g) {
		if a.AP2Mandate != "" {
			return true
		}
	}
	return false
}

// authCheck is the caller and input check shared by Authorize and
// AuthorizeAP2. A nil leaf comes with the reason to return.
func authCheck(cur realm, gid uint64, payee, paymentID string, deadline int64, ref string) (*Grant, int64, string) {
	leaf := getGrant(gid)
	if leaf == nil {
		return nil, 0, reasonNotFound
	}
	if !agentMatches(cur, leaf) {
		return nil, 0, reasonUnauth
	}
	if !validToken(paymentID) {
		panic("behalf: invalid paymentID")
	}
	checkRef(ref)
	if len(payee) > maxPayeeLen || !policy.ValidPayee(payee) {
		panic("behalf: invalid payee")
	}
	now := time.Now().Unix()
	if deadline <= now || deadline-now > maxHoldWindow {
		panic("behalf: deadline must be within 24 hours")
	}
	return leaf, now, ""
}

// AuthorizeAP2 is Authorize for a grant bound to an AP2 mandate (BindAP2):
// attestation is the grant verifier's ed25519 signature over ap2Message,
// stating that the closed mandate closedHash, presented under the bound open
// mandate, allows this payment. One AP2 hold per grant may be held at a time.
// Returns like Authorize, plus "not_ap2" and "mandate_in_use".
func AuthorizeAP2(cur realm, gid uint64, payee string, amount int64, paymentID string, deadline int64, ref, closedHash, attestation string) string {
	leaf, now, r := authCheck(cur, gid, payee, paymentID, deadline, ref)
	if leaf == nil {
		return r
	}
	if leaf.AP2Mandate == "" {
		return reasonNotAP2
	}
	if !isHex(closedHash, 64) {
		panic("behalf: closedHash must be 64 lowercase hex")
	}
	sig, err := hex.DecodeString(attestation)
	if err != nil || len(sig) != 64 {
		panic("behalf: attestation must be 128 hex")
	}
	pub, _ := hex.DecodeString(leaf.AP2Verifier)
	msg := ap2Message(cur.PkgPath(), gid, leaf.AP2Mandate, closedHash, payee, amount, paymentID, deadline, ref)
	if !ed25519.Verify(pub, []byte(msg), sig) {
		return deny(cur, leaf, payee, amount, paymentID, reasonUnauth)
	}
	if h := getHold(leaf.AP2Live); h != nil && h.State == stateHeld {
		return deny(cur, leaf, payee, amount, paymentID, reasonInUse)
	}
	r = placeHold(cur, leaf, payee, amount, paymentID, deadline, ref, now)
	if strings.HasPrefix(r, "ok:") {
		key := r[3:]
		leaf.AP2Live = key
		chain.Emit("AP2Presented", "hold", key, "grant", strconv.FormatUint(gid, 10), "mandate", leaf.AP2Mandate, "closed", closedHash)
	}
	return r
}

// ap2Message is the text an AP2 attestation signs. Its layout is shared with
// the off-chain verifier (bridge/internal/ap2) and must not change. No field
// contains a newline.
func ap2Message(realmPath string, gid uint64, mandate, closedHash, payee string, amount int64, paymentID string, deadline int64, ref string) string {
	return "behalf/ap2/v1\n" + runtime.ChainID() + "\n" + realmPath + "\n" +
		strconv.FormatUint(gid, 10) + "\n" + mandate + "\n" + closedHash + "\n" + payee + "\n" +
		strconv.FormatInt(amount, 10) + "\n" + paymentID + "\n" + strconv.FormatInt(deadline, 10) + "\n" + ref
}

func checkRef(ref string) {
	if ref != "" && !validToken(ref) {
		panic("behalf: invalid ref")
	}
}

// placeHold runs the payment evaluation for an already authenticated agent of
// leaf and, on success, reserves the funds. Inputs must already be validated.
// The tx signer is the agent, so gcSettled's storage refund goes to it.
func placeHold(cur realm, leaf *Grant, payee string, amount int64, paymentID string, deadline int64, ref string, now int64) string {
	gcRoot := mustGrant(leaf.Root)
	gcSettled(gcRoot, now)
	gcApprovals(gcRoot, now)
	pk := payKey(leaf.Root, paymentID)
	pa := getPre(pk)
	if holds.Has(pk) || pa != nil && pa.State == preRejected {
		return deny(cur, leaf, payee, amount, paymentID, reasonSettled)
	}
	if pa != nil && pa.live() {
		if now >= pa.Deadline {
			expirePre(pa)
			return policy.ReasonExpired
		}
		if pa.GrantID != leaf.ID || pa.Payee != payee || pa.Amount != amount {
			appendLog(leaf.ID, "denied", reasonBadState, payee, amount, paymentID)
			return reasonBadState
		}
	}

	req := policy.Request{Payee: payee, Amount: amount, Now: now}
	r := policy.Evaluate(leaf.Rules, leaf.Counters, req, effectivelyRevoked(leaf))
	if r != policy.ReasonOK && r != policy.ReasonNeedsApproval {
		return deny(cur, leaf, payee, amount, paymentID, r)
	}
	approval := r == policy.ReasonNeedsApproval
	anc := ancestors(leaf)
	for _, a := range anc {
		ra := policy.Evaluate(a.Rules, a.Counters, req, effectivelyRevoked(a))
		if ra == policy.ReasonNeedsApproval {
			approval = true
		} else if ra != policy.ReasonOK {
			return deny(cur, leaf, payee, amount, paymentID, reasonParent)
		}
	}
	root := leaf
	if len(anc) > 0 {
		root = anc[len(anc)-1]
	}
	if approval {
		if pa == nil || !pa.live() {
			return requestApproval(leaf, root, payee, amount, paymentID, deadline, now)
		}
		if pa.State == preApproved {
			// The approval waives only approve_above; every other check above still ran.
			approval = false
		} else {
			return policy.ReasonNeedsApproval + ":" + taskID(leaf.Root, pa)
		}
	}
	// amount > 0 here (Evaluate rejects non-positive amounts).
	if freeFunds(root) < amount {
		return deny(cur, leaf, payee, amount, paymentID, policy.ReasonBudgetExceeded)
	}
	if pa != nil && pa.State == preApproved {
		pa.State = preUsed
	}

	leaf.Counters = policy.Apply(leaf.Rules, leaf.Counters, amount, now)
	for _, a := range anc {
		a.Counters = policy.Apply(a.Rules, a.Counters, amount, now)
	}
	root.Held += amount
	holdCount++
	h := &Hold{
		GrantID: leaf.ID, Payee: payee, Amount: amount, PaymentID: paymentID,
		Deadline: deadline, Ref: ref, State: stateHeld, At: now,
	}
	holds.Set(pk, h)
	leaf.OpenHolds++
	chain.Emit("HoldAuthorized", holdAttrs(h, leaf)...)
	appendLog(leaf.ID, "authorized", "", payee, amount, paymentID)
	return "ok:" + pk
}

// Capture pays a held amount to its payee. Only the payee may call it, before
// the deadline.
func Capture(cur realm, holdKey string) string {
	h := getHold(holdKey)
	if h == nil {
		return reasonNotFound
	}
	if h.State != stateHeld {
		return reasonBadState
	}
	if time.Now().Unix() >= h.Deadline {
		return policy.ReasonExpired
	}
	if !isPayee(cur, h.Payee) {
		return reasonUnauth
	}
	payOut(cur, h)
	return policy.ReasonOK
}

// payOut sends a held amount to its payee. Callers must have checked State,
// deadline and caller.
func payOut(cur realm, h *Hold) {
	leaf := mustGrant(h.GrantID)
	root := mustGrant(leaf.Root)
	// Invariants; a send beyond the realm balance would abort the whole tx.
	if root.Held < h.Amount || escrow < h.Amount ||
		banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < h.Amount {
		panic("behalf: realm balance too low")
	}
	dest := address(h.Payee)
	if isRealmPayee(h.Payee) {
		dest = chain.PackageAddress(h.Payee)
	}
	h.State = "captured"
	leaf.OpenHolds--
	root.Held -= h.Amount
	root.Paid += h.Amount
	escrow -= h.Amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), dest, chain.Coins{{"ugnot", h.Amount}})
	chain.Emit("HoldCaptured", holdAttrs(h, leaf)...)
	agents.Record(cross(cur), leaf.Agent.String(), "captured", h.Payee, h.Amount)
	if isRealmPayee(h.Payee) && agents.IsRegistered(h.Payee) {
		agents.Record(cross(cur), h.Payee, "earned", leaf.Agent.String(), h.Amount)
	}
	appendLog(leaf.ID, "captured", "", h.Payee, h.Amount, h.PaymentID)
}

// release closes a held hold and undoes its counters on the leaf and every
// ancestor. Callers must first check State == held: it must never run twice
// for one hold.
func release(cur realm, h *Hold, state, eventType string) {
	leaf := mustGrant(h.GrantID)
	h.State = state
	leaf.OpenHolds--
	leaf.Counters = policy.Release(leaf.Counters, h.Amount, h.At, leaf.Rules)
	for _, a := range ancestors(leaf) {
		a.Counters = policy.Release(a.Counters, h.Amount, h.At, a.Rules)
	}
	root := mustGrant(leaf.Root)
	root.Held -= h.Amount
	chain.Emit(eventType, holdAttrs(h, leaf)...)
	agents.Record(cross(cur), leaf.Agent.String(), state, h.Payee, h.Amount)
	appendLog(leaf.ID, state, "", h.Payee, h.Amount, h.PaymentID)
}

// Void cancels a held payment. Payee only: a hold is the payee's escrow until
// its deadline; the owner recovers funds with Reclaim after it.
func Void(cur realm, holdKey string) string {
	h := getHold(holdKey)
	if h == nil {
		return reasonNotFound
	}
	if !isPayee(cur, h.Payee) {
		return reasonUnauth
	}
	if h.State != stateHeld {
		return reasonBadState
	}
	release(cur, h, "voided", "HoldVoided")
	return policy.ReasonOK
}

// Reclaim releases a held payment once its deadline has passed. Callable by
// anyone.
func Reclaim(cur realm, holdKey string) string {
	h := getHold(holdKey)
	if h == nil {
		return reasonNotFound
	}
	if h.State != stateHeld || time.Now().Unix() < h.Deadline {
		return reasonBadState
	}
	release(cur, h, "reclaimed", "HoldReclaimed")
	return policy.ReasonOK
}

// GetHold returns a hold as JSON, or {} if unknown. All string fields are
// validated at Authorize to need no escaping.
func GetHold(key string) string {
	h := getHold(key)
	if h == nil {
		return "{}"
	}
	i := func(v int64) string { return strconv.FormatInt(v, 10) }
	return `{"id":"` + key +
		`","grant":` + strconv.FormatUint(h.GrantID, 10) +
		`,"payee":"` + h.Payee +
		`","amount":` + i(h.Amount) +
		`,"paymentId":"` + h.PaymentID +
		`","deadline":` + i(h.Deadline) +
		`,"ref":"` + h.Ref +
		`","state":"` + h.State +
		`","at":` + i(h.At) + `}`
}

// HoldRef returns a hold's ref, "" for an unknown hold or one without.
func HoldRef(key string) string {
	if h := getHold(key); h != nil {
		return h.Ref
	}
	return ""
}

// HoldInfo is the typed form of GetHold for realm callers; ok is false for an
// unknown hold.
func HoldInfo(key string) (grant uint64, payee string, amount int64, paymentID string, state string, deadline int64, ok bool) {
	h := getHold(key)
	if h == nil {
		return 0, "", 0, "", "", 0, false
	}
	return h.GrantID, h.Payee, h.Amount, h.PaymentID, h.State, h.Deadline, true
}
