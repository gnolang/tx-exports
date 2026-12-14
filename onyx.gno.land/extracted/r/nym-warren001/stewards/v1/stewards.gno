// Package stewards is the Warren's government: a small council of human
// stewards, k of n of whom must agree before the world changes, and the
// public record of every act (docs/design-core.md §9.7, Governance).
//
// The world (gno.land/r/nym-warren001/world/v1) runs a room's code in its
// visitors' transactions, so a room that brings code registers unlisted and
// nobody can walk in until whoever governs listing has read that code. Once
// the world's admin offers governance to this realm (world.SetPolicy) and
// the stewards accept it (a proposal of kind accept), only this realm can
// list, unlist, set the spawn, offer the succession or hand governance on.
//
// Every act is a proposal: a kind, a target and a reason. Any steward may
// propose; the proposal executes in the transaction of the approval that
// brings it to the threshold (with a threshold of 1, proposing executes at
// once). A steward who is removed takes their approvals and their open
// proposals along. A proposal that is not executed within Lifetime blocks
// expires. Executed acts are
// kept, newest last, in a ring of ActsKept for the record (Render), and
// every step is a chain event.
//
// Authority comes from cur.Previous() alone: every entry point is a direct
// wallet call (a room's handler can never reach it), signed with the main
// key (not a session key), by a steward. The world checks the rest: its
// refusals ("the spawn room cannot be unlisted ...") reach the caller as
// they are and abort the approval that triggered them.
package stewards

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	MaxStewards = 9 // members of the council
	MaxEach     = 4 // open proposals per steward
	// MaxOpen is open proposals at once: room for every steward's MaxEach,
	// so no group of stewards can fill the slots and leave the others none.
	// (A removed steward's proposals go with them, see execute.) At full
	// size the proposals take ~76 KB, paid for by those who proposed them.
	MaxOpen   = MaxStewards * MaxEach
	ActsKept  = 32     // executed acts kept for the record
	Lifetime  = 168000 // blocks a proposal stays open: about a week at Onyx's 3.6 s a block
	MaxReason = 200    // bytes of a reason
)

// kinds is what a proposal may do, for messages.
const kinds = "list, unlist, spawn, successor, policy, accept, addmember, removemember, threshold"

// A proposal waits for approvals. target is canonical (a room's path, a
// realm path, an address, a digit, or ""); slug is the room's, for kinds
// that name one. approvals holds the stewards who approved, the proposer
// first; a steward who is removed leaves it, and their proposals close
// (execute).
type proposal struct {
	id           int
	kind, target string
	slug         string
	reason       string
	by           address
	approvals    []address
	height       int64 // proposed at; expires at height + Lifetime
}

var (
	self      string    // this realm's path
	members   []address // the stewards, in the order they joined
	threshold int       // approvals an act needs, 1..len(members)
	open      []*proposal
	acts      []string // ring of ActsKept executed acts, see record
	nacts     int      // acts ever executed; the next goes to acts[nacts%ActsKept]
	lastID    int      // ids are 1, 2, 3, ... in the order proposed
)

func init(cur realm) {
	self = cur.PkgPath()
	// During addpkg the previous realm is the publishing account, the first
	// steward. (Under gno test it is the empty address.)
	members = []address{cur.Previous().Address()}
	threshold = 1
	// Made at full size now, so that no act pays for the ring growing.
	acts = make([]string, 0, ActsKept)
}

// Propose puts an act to the stewards and counts the proposer's approval.
// kind is one of list, unlist, spawn (target: a room, by path or slug),
// successor (a world path; "" withdraws the offer), policy (a realm path;
// "" withdraws the offer), accept (no target: takes the governance the
// world offered this realm), addmember, removemember (an address) or
// threshold (a digit). reason says what was checked and why; it is kept
// with the act. It returns the proposal's id. If the threshold is 1, the
// act is done before Propose returns.
func Propose(cur realm, kind, target, reason string) int {
	by := steward(cur)
	reason = checkReason(reason)
	h := runtime.ChainHeight()
	p := &proposal{id: lastID + 1, kind: kind, reason: reason, by: by, height: h}
	p.target, p.slug = checkTarget(kind, target)
	prune(h)
	mine := 0
	for _, q := range open {
		if q.kind == p.kind && q.target == p.target {
			panic("stewards: #" + itoa(q.id) + " already proposes this; approve it instead")
		}
		if q.by == by {
			mine++
		}
	}
	if len(open) >= MaxOpen || mine >= MaxEach {
		panic("stewards: too many open proposals; approve, cancel or let some expire first")
	}
	chain.Emit("Proposed", "id", itoa(p.id), "kind", p.kind, "target", p.target, "by", by.String())
	if threshold <= 1 {
		execute(cur, p, []address{by})
	} else {
		p.approvals = []address{by}
		open = append(open, p)
	}
	lastID = p.id
	return p.id
}

// Approve adds the caller's approval to proposal id, and executes it if the
// approvals now reach the threshold. Approving twice is refused, unless the
// proposal already has enough approvals (the threshold was lowered since),
// in which case it executes.
func Approve(cur realm, id int) {
	by := steward(cur)
	i := find(id)
	p := open[i]
	if h := runtime.ChainHeight(); h >= p.height+Lifetime {
		panic("stewards: #" + itoa(id) + " expired at height " + itoa(int(p.height+Lifetime)) + "; propose it again")
	}
	approvals := p.approvals
	if !has(approvals, by) {
		approvals = append(approvals, by)
	} else if len(approvals) < threshold {
		panic("stewards: you have already approved #" + itoa(id))
	}
	if len(approvals) < threshold {
		p.approvals = approvals
		chain.Emit("Approved", "id", itoa(id), "by", by.String())
		return
	}
	// The act first: if the world refuses it, the whole transaction
	// aborts and the proposal stays as it was. Then p leaves open, found
	// again by id, because a removemember may have closed others and moved
	// it from index i.
	execute(cur, p, approvals)
	open = append(open[:find(id)], open[find(id)+1:]...)
}

// Cancel withdraws a proposal; only the steward who made it can.
func Cancel(cur realm, id int) {
	by := steward(cur)
	i := find(id)
	if open[i].by != by {
		panic("stewards: only the steward who proposed #" + itoa(id) + " can cancel it")
	}
	open = append(open[:i], open[i+1:]...)
	chain.Emit("Cancelled", "id", itoa(id), "by", by.String())
}

// steward is the gate of every entry point. It returns the caller, who
// comes from cur.Previous() and nowhere else. IsUserCall is never true for
// a call made by code, so no realm (and no room's handler) can govern
// through this one. Coins attached to a call would be stuck here, so the
// call is refused, which returns them; a session key may play, never
// govern.
func steward(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("stewards: call directly from a wallet")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("stewards: this call takes no coins")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("stewards: a session key cannot govern; sign with your main key")
	}
	if !has(members, prev.Address()) {
		panic("stewards: only a steward can do this")
	}
	return prev.Address()
}

// checkTarget validates a proposal's target for its kind before anyone
// approves it, and returns it canonical: rooms by path (and their slug, for
// links), whatever the proposer typed. The world checks again when the act
// is done, and so do the member kinds (memberChange), because the council
// may have changed meanwhile.
func checkTarget(kind, target string) (string, string) {
	switch kind {
	case "list", "unlist", "spawn":
		// Whether it is listed is not checked here: finding that field in
		// RoomJSON costs several million gas (strings.Index is interpreted
		// here), and listing a listed room changes nothing in the world.
		js := world.RoomJSON(target)
		if js == "null" {
			panic("stewards: there is no room " + quote(target))
		}
		return field(js, "path"), field(js, "slug")
	case "successor":
		if target != "" {
			checkPath(target, kit.WorldPrefix)
		}
	case "policy":
		if target != "" {
			checkPath(target, "gno.land/r/")
		}
		if target == self {
			panic("stewards: that is this realm")
		}
	case "accept":
		if target != "" {
			panic("stewards: accept takes no target")
		}
	case "addmember", "removemember", "threshold":
		memberChange(kind, target)
	default:
		panic("stewards: unknown kind " + quote(kind) + "; kinds are " + kinds)
	}
	return target, ""
}

// memberChange checks a change to the council against the council as it is
// now, and returns the new threshold for kind threshold. The council can
// never become unable to act: the threshold stays between 1 and the number
// of stewards, so a steward is removed only if enough remain.
func memberChange(kind, target string) int {
	a := address(target)
	switch kind {
	case "addmember":
		if !canonical(a) {
			panic("stewards: " + quote(target) + " is not a valid address in lower case")
		}
		if has(members, a) {
			panic("stewards: " + target + " is already a steward")
		}
		if len(members) >= MaxStewards {
			panic("stewards: the council is full (" + itoa(MaxStewards) + ")")
		}
	case "removemember":
		if !has(members, a) {
			panic("stewards: " + quote(target) + " is not a steward")
		}
		if len(members)-1 < threshold {
			panic("stewards: removing " + target + " would leave fewer stewards than the threshold (" + itoa(threshold) + "); lower it first")
		}
	case "threshold":
		if len(target) != 1 || target[0] < '1' || target[0] > '9' || int(target[0]-'0') > len(members) {
			panic("stewards: a threshold is a number from 1 to " + itoa(len(members)) + ", the number of stewards")
		}
		return int(target[0] - '0')
	}
	return 0
}

// execute does an act whose approvals reached the threshold, then records
// it. The world's own checks run inside its setters and abort the
// transaction with the world's message when they refuse.
func execute(cur realm, p *proposal, approvals []address) {
	switch p.kind {
	case "list", "unlist":
		world.SetListed(cross(cur), p.target, p.kind == "list")
	case "spawn":
		world.SetSpawn(cross(cur), p.target)
	case "successor":
		world.SetSuccessor(cross(cur), p.target)
	case "policy":
		world.SetPolicy(cross(cur), p.target)
	case "accept":
		world.AcceptPolicy(cross(cur))
	case "addmember":
		memberChange(p.kind, p.target)
		members = append(members, address(p.target))
	case "removemember":
		memberChange(p.kind, p.target)
		gone := address(p.target)
		members = without(members, gone)
		// A steward who leaves takes their approvals along, since an act
		// needs the threshold from stewards who serve when it is done, and
		// their open proposals, which nobody else could cancel. (Not p: a
		// steward may propose their own removal, and Approve closes p.)
		kept := make([]*proposal, 0, len(open))
		for _, q := range open {
			if q.by == gone && q.id != p.id {
				chain.Emit("Cancelled", "id", itoa(q.id), "by", gone.String())
				continue
			}
			if has(q.approvals, gone) {
				q.approvals = without(q.approvals, gone)
			}
			kept = append(kept, q)
		}
		open = kept
	case "threshold":
		threshold = memberChange(p.kind, p.target)
	}
	record(p, approvals)
	chain.Emit("Executed", "id", itoa(p.id), "kind", p.kind, "target", p.target)
}

// record keeps an executed act in the ring: height, id, kind, target,
// slug, the approving stewards (comma-separated) and the reason, joined by
// sep. Reasons are cleaned (no control bytes), and the other fields are
// paths, digits and addresses, so none contains sep.
const sep = "\x1f"

func record(p *proposal, approvals []address) {
	by := ""
	for i, a := range approvals {
		if i > 0 {
			by += ","
		}
		by += a.String()
	}
	e := itoa(int(runtime.ChainHeight())) + sep + itoa(p.id) + sep + p.kind + sep + p.target + sep + p.slug + sep + by + sep + p.reason
	if len(acts) < ActsKept {
		acts = append(acts, e)
	} else {
		acts[nacts%ActsKept] = e
	}
	nacts++
}

// prune drops the proposals that have expired (writing open only then).
func prune(h int64) {
	for i := 0; i < len(open); {
		if h < open[i].height+Lifetime {
			i++
			continue
		}
		chain.Emit("Expired", "id", itoa(open[i].id))
		open = append(open[:i], open[i+1:]...)
	}
}

// find returns the index in open of proposal id, or refuses.
func find(id int) int {
	for i, p := range open {
		if p.id == id {
			return i
		}
	}
	panic("stewards: there is no open proposal #" + itoa(id))
}

// without returns a new slice of xs without a.
func without(xs []address, a address) []address {
	out := make([]address, 0, len(xs))
	for _, x := range xs {
		if x != a {
			out = append(out, x)
		}
	}
	return out
}

func has(xs []address, a address) bool {
	for _, x := range xs {
		if x == a {
			return true
		}
	}
	return false
}
