// Package pqcouncil is M-of-N approval by pqid identities. A council is a
// fixed list of identity IDs and a threshold. Anyone may create a council.
// Only a member may propose a short text resolution to it, with its own
// post-quantum signature over the council number and the exact text;
// proposing counts as the proposer's approval. Each other member approves
// with its own signature, one per call, submitted by anyone. When the
// threshold is reached the resolution is marked passed. Nothing is paid out.
//
// Listing an identity in a council is not its consent. A member is shown as
// confirmed only after its first valid signature for that council (a
// proposal or an approval), and a council is shown as unconfirmed until
// every member is confirmed.
//
// An approval signs the council number, the proposal number and the exact
// proposal text, so it cannot be moved to another proposal or council. A
// proposal signs the council number and the text but not the proposal
// number, which is a global counter anyone can move by proposing elsewhere;
// the pqid nonce stops a replay.
//
// There is no recovery: a council whose members lose or revoke their keys,
// so that fewer active members remain than the threshold, can never pass
// anything again.
package pqcouncil

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const (
	MaxMembers = 20
	MaxText    = 280 // bytes of proposal text
	// maxMembersArg bounds the members argument before it is split: 20 IDs
	// of at most 67 bytes (pq1 + 64 hex) and the commas between them.
	maxMembersArg = MaxMembers*68 - 1
)

type council struct {
	n         int
	members   []string
	threshold int
	createdAt int64
	confirmed *avl.Tree // member ID -> int64, height of its first valid signature here
	proposals *avl.Tree // seqKey(p) -> *proposal, this council's proposals
}

type proposal struct {
	n         int
	council   int
	proposer  string
	text      string
	createdAt int64
	approvals *avl.Tree // member ID -> key ID that signed (the proposer's included)
	passedAt  int64     // 0 until the threshold is reached
}

var (
	selfPath  string
	councils  *avl.Tree // seqKey(n) -> *council, fixed once created
	proposals *avl.Tree // seqKey(n) -> *proposal
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	councils, proposals = avl.NewTree(), avl.NewTree()
}

// NewCouncil creates a council of the comma-separated pqid IDs in members,
// each an existing active identity, and returns its number. Anyone may
// create one; the members are listed as unconfirmed until each signs.
func NewCouncil(cur realm, members string, threshold int) int {
	if len(members) > maxMembersArg {
		panic("pqcouncil: members must be at most " + strconv.Itoa(MaxMembers) + " comma-separated pqid IDs")
	}
	ids := strings.Split(members, ",")
	if len(ids) > MaxMembers {
		panic("pqcouncil: at most " + strconv.Itoa(MaxMembers) + " members")
	}
	for i, id := range ids {
		if !pqid.IsActive(id) {
			panic("pqcouncil: " + quote(id) + " is not an active pqid identity")
		}
		if contains(ids[:i], id) {
			panic("pqcouncil: duplicate member " + id)
		}
	}
	if threshold < 1 || threshold > len(ids) {
		panic("pqcouncil: threshold must be between 1 and the number of members")
	}
	n := councils.Size()
	councils.Set(seqKey(n), &council{n: n, members: ids, threshold: threshold, createdAt: runtime.ChainHeight(),
		confirmed: avl.NewTree(), proposals: avl.NewTree()})
	chain.Emit("PQCouncil", "council", strconv.Itoa(n), "members", strconv.Itoa(len(ids)),
		"threshold", strconv.Itoa(threshold))
	return n
}

// Propose adds a resolution to council c, proposed by member id, and
// returns its number. sig is by the member's current key over
// DigestPropose(c, id, text, deadline). Proposing counts as id's approval,
// so with threshold 1 the proposal passes at once.
func Propose(cur realm, c int, id string, text string, deadline int64, sig []byte) int {
	cl := mustCouncil(c)
	payload := proposePayload(c, text)
	if !contains(cl.members, id) {
		panic("pqcouncil: " + quote(id) + " is not a member of council " + strconv.Itoa(c))
	}
	_, _, key := pqid.Authorize(cross(cur), id, deadline, payload, sig)

	n := proposals.Size()
	h := runtime.ChainHeight()
	pr := &proposal{n: n, council: c, proposer: id, text: text, createdAt: h, approvals: avl.NewTree()}
	proposals.Set(seqKey(n), pr)
	cl.proposals.Set(seqKey(n), pr)
	chain.Emit("PQPropose", "council", strconv.Itoa(c), "proposal", strconv.Itoa(n), "id", id, "key", key)
	record(cl, pr, id, key)
	return n
}

// Approve records member id's approval of proposal p of council c. sig is by
// the member's current key over DigestApprove(c, p, id, deadline).
func Approve(cur realm, c int, p int, id string, deadline int64, sig []byte) {
	pr := mustProposal(c, p)
	cl := councilOf(pr)
	if !contains(cl.members, id) {
		panic("pqcouncil: " + quote(id) + " is not a member of council " + strconv.Itoa(c))
	}
	if pr.passedAt != 0 {
		panic("pqcouncil: proposal already passed")
	}
	if pr.approvals.Has(id) {
		panic("pqcouncil: " + id + " already approved")
	}
	_, _, key := pqid.Authorize(cross(cur), id, deadline, approvePayload(c, p, pr.text), sig)
	chain.Emit("PQApprove", "council", strconv.Itoa(c), "proposal", strconv.Itoa(p), "id", id, "key", key)
	record(cl, pr, id, key)
}

// record stores id's approval (signed by key) of pr, confirms id as a member
// of cl if this is its first signature here, and marks pr passed at the
// threshold.
func record(cl *council, pr *proposal, id, key string) {
	h := runtime.ChainHeight()
	pr.approvals.Set(id, key)
	if !cl.confirmed.Has(id) {
		cl.confirmed.Set(id, h)
	}
	if pr.approvals.Size() >= cl.threshold {
		pr.passedAt = h
		chain.Emit("PQPassed", "council", strconv.Itoa(pr.council), "proposal", strconv.Itoa(pr.n))
	}
}

// DigestPropose returns the pqid message (base64) id's key signs to propose
// text to council c.
func DigestPropose(c int, id string, text string, deadline int64) string {
	mustCouncil(c)
	return pqid.DigestAuthorize(selfPath, id, deadline, proposePayload(c, text))
}

// DigestApprove returns the pqid message (base64) id's key signs to approve
// proposal p of council c.
func DigestApprove(c int, p int, id string, deadline int64) string {
	pr := mustProposal(c, p)
	return pqid.DigestAuthorize(selfPath, id, deadline, approvePayload(c, p, pr.text))
}

// IsConfirmed reports whether member id of council c has signed for it.
func IsConfirmed(c int, id string) bool {
	cl, ok := councils.Get(seqKey(c)).(*council)
	return ok && cl.confirmed.Has(id)
}

// proposePayload checks the text and returns "propose|<council>|<text>":
// a decimal number, then the text as the last field.
func proposePayload(c int, text string) string {
	if text == "" || len(text) > MaxText || !utf8.ValidString(text) || strings.IndexFunc(text, isControl) >= 0 {
		panic("pqcouncil: text must be 1 to " + strconv.Itoa(MaxText) + " bytes of UTF-8 without control characters")
	}
	return "propose|" + strconv.Itoa(c) + "|" + text
}

// approvePayload is "approve|<council>|<proposal>|<text>": two decimal
// numbers, then the text as the last field.
func approvePayload(c, p int, text string) string {
	return "approve|" + strconv.Itoa(c) + "|" + strconv.Itoa(p) + "|" + text
}

func mustCouncil(c int) *council {
	cl, ok := councils.Get(seqKey(c)).(*council)
	if !ok {
		panic("pqcouncil: no council " + strconv.Itoa(c))
	}
	return cl
}

// mustProposal returns proposal p, checking that it belongs to council c.
func mustProposal(c, p int) *proposal {
	pr, ok := proposals.Get(seqKey(p)).(*proposal)
	if !ok || pr.council != c {
		panic("pqcouncil: no proposal " + strconv.Itoa(p) + " in council " + strconv.Itoa(c))
	}
	return pr
}

func councilOf(pr *proposal) *council { return councils.Get(seqKey(pr.council)).(*council) }

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func isControl(r rune) bool { return r < 0x20 || r == 0x7f }

func quote(s string) string {
	if len(s) > 70 {
		s = s[:70] + "..."
	}
	return strconv.Quote(s)
}

func seqKey(n int) string {
	if n < 0 {
		return "-"
	}
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
