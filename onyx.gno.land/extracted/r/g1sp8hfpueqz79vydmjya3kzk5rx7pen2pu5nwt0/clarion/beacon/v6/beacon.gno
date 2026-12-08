// Package beacon (deployed as r/clarion/beacon/v6) is Clarion's randomness
// beacon with Guaranteed Fairness: every result comes with an economic
// guarantee enforced by the realm itself, not a disclaimer in a README.
//
// How one request works:
//
//  1. Request(stakeAtRisk, minRevealers). The consumer says how much value
//     rides on the result. The realm fixes two deadlines up front:
//     commitDeadline and revealDeadline.
//  2. Commit phase (height <= commitDeadline). Anyone joins by committing
//     Combine(secret, salt) and bonding at least RequiredBond(id), which is
//     always strictly greater than stakeAtRisk.
//  3. Reveal phase (commitDeadline < height <= revealDeadline). Joiners
//     open their secrets. No one can join any more, so nobody can pick a
//     secret after seeing other people's reveals.
//  4. Fulfill (height > revealDeadline). If at least minRevealers revealed,
//     the result is Combine(domain, reveals in address order). If not, the
//     request FAILS openly. It never falls back to predictable "randomness".
//
// Why this is a guarantee: the only way left to influence a result is for a
// joiner to withhold their reveal after seeing everyone else's. That burns
// their whole bond, and every bond is larger than everything riding on the
// result. The bond is burned rather than paid to the other revealers, so an
// attacker running several joiners cannot collect its own forfeit back
// (that was the v5 gap, found in review). Biasing a Clarion result always
// loses money. SecurityMargin(id) reports exactly how much.
//
// Every input is public, every result can be recomputed by anyone (see
// GetRequest and GetReveals), and the realm re-verifies its own results:
// Recheck(id) recomputes on-chain and keeps a public count, VerifyReceipt
// lets other realms check a result inside their own code, and Render
// re-runs the verification every time the page is viewed.
package beacon

import (
	"chain/runtime"
	"sort"
	"strconv"

	pbeacon "gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon"
	"gno.land/p/nt/avl/v0"
)

// Request status values.
const (
	StatusCommit    = "commit"    // accepting joins
	StatusReveal    = "reveal"    // accepting reveals
	StatusReady     = "ready"     // reveal window over, waiting for Fulfill
	StatusFulfilled = "fulfilled" // result published
	StatusFailed    = "failed"    // not enough revealers; no result, bonds settled
)

type request struct {
	ID             uint64
	Requester      address
	ConsumerPkg    string
	RequestBlock   int64
	CommitDeadline int64
	RevealDeadline int64
	StakeAtRisk    int64 // ugnot riding on this result, declared by the consumer
	RequiredBond   int64 // per joiner; always > StakeAtRisk and >= params.MinBond
	MinRevealers   int

	commits map[string][32]byte
	reveals map[string][]byte
	bonds   map[string]int64
	reward  int64 // ugnot added via Fund, split among revealers

	done     bool // Fulfill has run (fulfilled or failed)
	failed   bool
	Result   [32]byte
	rechecks int
	lastBy   string
	lastAt   int64
}

var (
	requests avl.Tree // key: zero-padded id -> *request
	nextID   uint64
)

// Request opens a new randomness request.
//
// stakeAtRisk is the value (in ugnot) that depends on this result, e.g. the
// pot of the game using it. Every joiner must bond more than this, so
// withholding a reveal to bias the outcome can never pay. Pass 0 for
// low-stakes uses; params.MinBond still applies.
//
// minRevealers is how many independent reveals the result needs. It is
// raised to params.MinRevealers if lower.
func Request(cur realm, stakeAtRisk int64, minRevealers int) (id uint64, commitDeadline, revealDeadline int64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	if stakeAtRisk < 0 {
		panic("clarion/beacon: stakeAtRisk must not be negative")
	}
	if stakeAtRisk > maxStake {
		panic("clarion/beacon: stakeAtRisk too large")
	}
	p := current()
	if minRevealers < p.MinRevealers {
		minRevealers = p.MinRevealers
	}
	if minRevealers > maxRevealers {
		panic("clarion/beacon: minRevealers too large")
	}

	h := runtime.ChainHeight()
	caller := cur.Previous()

	required := p.MinBond
	if stakeAtRisk+1 > required {
		required = stakeAtRisk + 1
	}

	id = nextID
	nextID++
	req := &request{
		ID:             id,
		Requester:      caller.Address(),
		ConsumerPkg:    caller.PkgPath(),
		RequestBlock:   h,
		CommitDeadline: h + p.CommitBlocks,
		RevealDeadline: h + p.CommitBlocks + p.RevealBlocks,
		StakeAtRisk:    stakeAtRisk,
		RequiredBond:   required,
		MinRevealers:   minRevealers,
		commits:        make(map[string][32]byte),
		reveals:        make(map[string][]byte),
		bonds:          make(map[string]int64),
	}
	requests.Set(key(id), req)
	return id, req.CommitDeadline, req.RevealDeadline
}

// Join commits a secret to request id and bonds GNOT behind it. Attach at
// least RequiredBond(id) ugnot with -send. Only allowed during the commit
// phase, and only once per address.
func Join(cur realm, id uint64, commit [32]byte) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	req := mustGet(id)
	if runtime.ChainHeight() > req.CommitDeadline {
		panic("clarion/beacon: commit phase is over")
	}
	caller := cur.Previous().Address().String()
	if _, dup := req.commits[caller]; dup {
		panic("clarion/beacon: already joined")
	}
	if len(req.commits) >= maxJoiners {
		panic("clarion/beacon: request is full")
	}
	sent := takeDeposit(cur)
	if sent < req.RequiredBond {
		panic("clarion/beacon: bond too small, attach at least " +
			strconv.FormatInt(req.RequiredBond, 10) + "ugnot")
	}
	req.commits[caller] = commit
	req.bonds[caller] = sent
}

// Reveal opens a secret committed earlier. Only allowed during the reveal
// phase. A secret that does not match its commit is rejected.
func Reveal(cur realm, id uint64, secret, salt []byte) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	req := mustGet(id)
	h := runtime.ChainHeight()
	if h <= req.CommitDeadline {
		panic("clarion/beacon: reveal phase has not started")
	}
	if h > req.RevealDeadline {
		panic("clarion/beacon: reveal phase is over")
	}
	if len(secret) == 0 || len(secret) > maxSecretLen || len(salt) > maxSecretLen {
		panic("clarion/beacon: secret or salt has a bad length")
	}
	caller := cur.Previous().Address().String()
	commit, ok := req.commits[caller]
	if !ok {
		panic("clarion/beacon: no commit for this request")
	}
	if _, already := req.reveals[caller]; already {
		panic("clarion/beacon: already revealed")
	}
	if !pbeacon.VerifyCommit(commit, secret, salt) {
		panic("clarion/beacon: secret does not match commit")
	}
	req.reveals[caller] = secret
}

// Fund adds a reward (attach ugnot with -send) that is split among the
// honest revealers of request id. It gives people a reason to show up.
// Allowed until the reveal phase ends.
func Fund(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	req := mustGet(id)
	if runtime.ChainHeight() > req.RevealDeadline || req.done {
		panic("clarion/beacon: request no longer accepts funding")
	}
	sent := takeDeposit(cur)
	if sent <= 0 {
		panic("clarion/beacon: attach some ugnot to fund a request")
	}
	req.reward += sent
}

// Fulfill closes request id once its reveal phase is over. Anyone can call
// it. With enough revealers it publishes the result; otherwise the request
// fails openly. Either way, bonds and rewards are settled exactly once:
// revealers get their bond back plus an equal share of the reward, and
// withheld bonds are burned. A second call is a no-op.
func Fulfill(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	req := mustGet(id)
	if req.done {
		return
	}
	if runtime.ChainHeight() <= req.RevealDeadline {
		panic("clarion/beacon: reveal phase is not over yet")
	}
	req.done = true

	if len(req.reveals) >= req.MinRevealers {
		req.Result = compute(req)
	} else {
		req.failed = true
	}
	settle(cur, req)

	if !req.failed {
		recordUsage(cur, req.ConsumerPkg)
	}
}

// compute is the one definition of a v6 result. Anyone can reproduce it:
// Combine("clarion-v6|<id>", secret_1, ..., secret_n) with secrets in
// ascending address order (the order GetReveals prints them in).
func compute(req *request) [32]byte {
	sources := [][]byte{[]byte(domain(req.ID))}
	for _, addr := range sortedReveals(req) {
		sources = append(sources, req.reveals[addr])
	}
	return pbeacon.Combine(sources...)
}

func domain(id uint64) string {
	return "clarion-v6|" + strconv.FormatUint(id, 10)
}

// Recheck makes the realm recompute request id's result from its stored
// reveals, right now, and records who asked. It panics if the recomputed
// value does not match the published one. Every successful call adds to a
// public verification count shown on the request's page.
func Recheck(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	req := mustGet(id)
	if !req.done || req.failed {
		panic("clarion/beacon: only fulfilled requests can be rechecked")
	}
	if compute(req) != req.Result {
		panic("clarion/beacon: RECHECK FAILED, result does not match its inputs")
	}
	req.rechecks++
	req.lastBy = cur.Previous().Address().String()
	req.lastAt = runtime.ChainHeight()
}

// VerifyReceipt lets any realm check a Clarion result inside its own code:
// true only if request id is fulfilled, result is its published value, and
// recomputing from the stored reveals gives that same value.
func VerifyReceipt(id uint64, result [32]byte) bool {
	v := requests.Get(key(id))
	if v == nil {
		return false
	}
	req := v.(*request)
	if !req.done || req.failed {
		return false
	}
	return req.Result == result && compute(req) == result
}

// GetRandomness returns request id's result once it is fulfilled.
func GetRandomness(id uint64) (result [32]byte, ok bool) {
	v := requests.Get(key(id))
	if v == nil {
		return [32]byte{}, false
	}
	req := v.(*request)
	if !req.done || req.failed {
		return [32]byte{}, false
	}
	return req.Result, true
}

// Status returns request id's current phase (see the Status* constants).
func Status(id uint64) string {
	return status(mustGet(id))
}

func status(req *request) string {
	if req.done {
		if req.failed {
			return StatusFailed
		}
		return StatusFulfilled
	}
	h := runtime.ChainHeight()
	switch {
	case h <= req.CommitDeadline:
		return StatusCommit
	case h <= req.RevealDeadline:
		return StatusReveal
	default:
		return StatusReady
	}
}

// SecurityMargin reports the guarantee behind request id: costToBias is the
// least any single joiner would burn by withholding their reveal (the
// cheapest possible attack), and stakeAtRisk is what the consumer declared.
// costToBias > stakeAtRisk always holds once anyone has joined, because the
// realm refuses smaller bonds. costToBias is 0 while nobody has joined.
func SecurityMargin(id uint64) (costToBias, stakeAtRisk int64) {
	req := mustGet(id)
	return minBond(req), req.StakeAtRisk
}

func minBond(req *request) int64 {
	var m int64 = -1
	for _, b := range req.bonds {
		if m < 0 || b < m {
			m = b
		}
	}
	if m < 0 {
		return 0
	}
	return m
}

// RequiredBond is the minimum bond a joiner must attach for request id.
func RequiredBond(id uint64) int64 {
	return mustGet(id).RequiredBond
}

// GetRequest returns request id's public record as one pipe-delimited
// string (a format this realm controls, so verifiers never guess at Gno's
// struct encoding). Fields, in order:
// requestBlock|commitDeadline|revealDeadline|consumerPkg|status|resultHex|
// stakeAtRisk|requiredBond|minRevealers|joined|revealed|costToBias|rechecks
func GetRequest(id uint64) (record string, ok bool) {
	v := requests.Get(key(id))
	if v == nil {
		return "", false
	}
	req := v.(*request)
	resultHex := ""
	if req.done && !req.failed {
		resultHex = toHex(req.Result[:])
	}
	record = i64(req.RequestBlock) + "|" + i64(req.CommitDeadline) + "|" + i64(req.RevealDeadline) + "|" +
		req.ConsumerPkg + "|" + status(req) + "|" + resultHex + "|" +
		i64(req.StakeAtRisk) + "|" + i64(req.RequiredBond) + "|" + strconv.Itoa(req.MinRevealers) + "|" +
		strconv.Itoa(len(req.commits)) + "|" + strconv.Itoa(len(req.reveals)) + "|" +
		i64(minBond(req)) + "|" + strconv.Itoa(req.rechecks)
	return record, true
}

// GetReveals returns request id's revealed secrets as "addr=hexsecret"
// pairs, comma-separated, in ascending address order: exactly the order
// compute folds them in.
func GetReveals(id uint64) (record string, ok bool) {
	v := requests.Get(key(id))
	if v == nil {
		return "", false
	}
	req := v.(*request)
	for i, addr := range sortedReveals(req) {
		if i > 0 {
			record += ","
		}
		record += addr + "=" + toHex(req.reveals[addr])
	}
	return record, true
}

// RequestCount is how many requests have ever been opened.
func RequestCount() uint64 { return nextID }

type strSlice []string

func (s strSlice) Len() int           { return len(s) }
func (s strSlice) Less(i, j int) bool { return s[i] < s[j] }
func (s strSlice) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

func sortedReveals(req *request) []string {
	var addrs []string
	for a := range req.reveals {
		addrs = append(addrs, a)
	}
	sort.Sort(strSlice(addrs))
	return addrs
}

func sortedCommits(req *request) []string {
	var addrs []string
	for a := range req.commits {
		addrs = append(addrs, a)
	}
	sort.Sort(strSlice(addrs))
	return addrs
}

func mustGet(id uint64) *request {
	v := requests.Get(key(id))
	if v == nil {
		panic("clarion/beacon: unknown request")
	}
	return v.(*request)
}

// key zero-pads ids so avl's lexical order is numeric order.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }

const hexDigits = "0123456789abcdef"

func toHex(b []byte) string {
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2] = hexDigits[c>>4]
		out[i*2+1] = hexDigits[c&0x0f]
	}
	return string(out)
}

// Hard limits that keep every loop and payout bounded.
const (
	maxJoiners   = 64
	maxRevealers = 64
	maxSecretLen = 256
	maxStake     = int64(1) << 50 // far above GNOT supply in ugnot, keeps +1 and sums overflow-free
)
