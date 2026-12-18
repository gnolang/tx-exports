// Package arena (path .../falsis/cost2/arena/v2) is Falsis — Life Arena,
// version 2: everything in arena v1, plus data-availability challenges.
//
// Version 1 assumes the proposer publishes the trace. A proposer who posts a
// lie and withholds the data could not be challenged. Version 2 removes that
// escape: any watcher can ask, on-chain, for the committed leaf of one
// generation (RequestLeaf). The proposer must reveal it with its Merkle path
// within RevealWindow blocks (RevealLeaf), or lose the bond (SlashSilent).
// Since a watcher can compute every honest leaf itself, it binary-searches
// the revealed leaves for the first wrong generation in about log2(gens)
// requests, then submits the usual one-step Challenge with the revealed
// paths. A silent proposer loses by timeout; a talking one exposes the lie.
//
// Request bonds are escrowed, not paid on answer. When the claim is slashed, every request bond goes back to the
// watcher who paid it, so catching a liar costs the watcher only gas and a
// liar cannot recover its bond from the watcher's requests. When an honest
// claim is finalized, the escrowed request bonds go to the proposer, so
// spamming an honest proposer with requests still costs the spammer.
//
// Storage is laid out so that a request costs the watcher almost nothing to
// store: the pending request lives in fixed fields of the claim, and each
// revealed leaf with its Merkle path is kept as one packed string. (In Gno
// the account that creates storage pays its deposit; the prototypes arena2
// and arena3 kept requests and paths as separate objects, which made a
// watcher pay more in storage than a request bond.)
//
// Compute anywhere, verify on Gno.land. A proposer runs a long Game of Life
// simulation off-chain and posts a claim: "this seed, after G generations,
// becomes this board". The claim carries the Merkle root of the whole trace
// and a GNOT bond. During the challenge window anyone who recomputes the
// trace and finds a wrong generation submits a one-step fraud proof; the
// realm recomputes that single generation, and if the proposer lied the bond
// goes to the challenger. Otherwise the claim is final and the bond returns.
//
// The chain never runs the whole simulation. It only ever runs one step.
package arena

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/life"
	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/trace"
)

const (
	// Denom is the only coin accepted as a bond.
	Denom = "ugnot"
	// MinBond is the smallest bond a claim can carry (1 GNOT). It must stay
	// well above a challenger's gas + storage deposit, or catching a liar
	// would not pay.
	MinBond int64 = 1000000
	// MinWindow and MaxWindow bound the challenge window, in blocks.
	MinWindow int64 = 30
	MaxWindow int64 = 200000
	// MaxURILen bounds the published trace location.
	MaxURILen = 200
	// MaxDiffStored bounds the disagreeing cells kept for the visual diff,
	// which keeps the challenger's storage deposit small and fixed.
	MaxDiffStored = 64

	// RequestBond is the exact amount a watcher attaches to RequestLeaf.
	// It is escrowed until the claim closes: refunded to the watcher if the
	// claim is slashed (by Challenge or SlashSilent), paid to the proposer
	// if the claim is finalized.
	RequestBond int64 = 100000
	// RevealWindow is the number of blocks the proposer has to answer a
	// request. Every answer also keeps the challenge window open for at
	// least this long, so the watcher has time for its next step.
	RevealWindow int64 = 30
	// MaxRequests bounds how long requests can keep one claim open:
	// a binary search over 4,096 generations needs 12.
	MaxRequests = 40
)

// Status of a claim. Transitions are one-way: Open -> Slashed or
// Open -> Finalized. Nothing ever leaves Slashed or Finalized, so a bond is
// paid out at most once.
type Status int

const (
	StatusOpen Status = iota
	StatusSlashed
	StatusFinalized
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusSlashed:
		return "slashed"
	case StatusFinalized:
		return "final"
	}
	return "unknown"
}

// Claim is one posted computation.
type Claim struct {
	ID       int
	Proposer address
	Seed     life.Board
	Final    life.Board
	Gens     int
	Root     trace.Hash
	TraceURI string
	Bond     int64
	OpenedAt int64
	Deadline int64 // last block at which a challenge is accepted
	Status   Status

	// Set when the claim leaves Open.
	ClosedAt    int64
	Challenger  address
	FraudGen    int
	Computed    life.Board // what the chain computed for FraudGen
	ClaimedLeaf trace.Hash // what the proposer committed for FraudGen
	// If the challenger supplied the proposer's full board, the cells where
	// it disagrees with Computed (index r*64+c, at most MaxDiffStored) are
	// kept instead of a second 512-byte board.
	HasClaimed bool
	DiffCount  int
	DiffCells  []int

	// Data availability (version 2).
	// The pending request (at most one at a time) lives in plain fields.
	Pending    bool
	PendingGen int
	PendingBy  address
	PendingDue int64 // last block at which RevealLeaf is accepted

	Requests    int       // requests made so far (<= MaxRequests)
	RevealGens  []int     // generations proven on-chain, endpoints included
	RevealData  []string  // for each: leaf (32 bytes) || path (depth × 32 bytes)
	Escrow      []address // requester of each answered request; one RequestBond each
	Unavailable bool      // slashed because a requested leaf was not revealed
}

func (c *Claim) revealIndex(gen int) int {
	for i, g := range c.RevealGens {
		if g == gen {
			return i
		}
	}
	return -1
}

func (c *Claim) addReveal(gen int, leaf trace.Hash, path []trace.Hash) {
	b := make([]byte, 0, 32*(1+len(path)))
	b = append(b, leaf[:]...)
	for _, h := range path {
		b = append(b, h[:]...)
	}
	c.RevealGens = append(c.RevealGens, gen)
	c.RevealData = append(c.RevealData, string(b))
}

func (c *Claim) clearPending() {
	c.Pending = false
	c.PendingGen = 0
	c.PendingBy = ""
	c.PendingDue = 0
}

var (
	claims      []*Claim
	totalLocked int64 // sum of bonds of open claims (solvency invariant)
	reqLocked   int64 // request bonds held: pending requests + escrow of answered ones
	slashedSum  int64
	benchRuns   int

	// Status counters, kept so Render never has to walk every claim.
	openCount, slashedCount, finalCount int
)

// OpenClaim posts a computation. Attach the bond with -send (ugnot only).
//
//	seedHex, finalHex  boards as 1024 hex chars (life.Board.Hex)
//	gens               number of generations, 1..4096
//	rootHex            Merkle root of the trace (64 hex chars)
//	seedPath           Merkle path of generation 0
//	finalPath          Merkle path of generation gens
//	window             challenge window in blocks
//	traceURI           where the leaf hashes are published (http/https/ipfs)
//
// Both ends of the trace are checked against the root before the claim is
// accepted, so a proposer cannot later swap the seed or the result.
func OpenClaim(cur realm, seedHex, finalHex string, gens int, rootHex, seedPath, finalPath string, window int64, traceURI string) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("arena: OpenClaim must be called directly by a user")
	}
	bond := exactBond(unsafe.OriginSend())
	if window < MinWindow || window > MaxWindow {
		panic("arena: window must be between " + i64(MinWindow) + " and " + i64(MaxWindow) + " blocks")
	}
	if !trace.ValidGens(gens) {
		panic("arena: gens must be between 1 and " + strconv.Itoa(trace.MaxGenerations))
	}
	if !validURI(traceURI) {
		panic("arena: traceURI must be http(s):// or ipfs://, at most 200 safe characters")
	}
	seed := mustBoard(seedHex, "seed")
	final := mustBoard(finalHex, "final")
	root := mustHash(rootHex, "root")
	depth := trace.Depth(gens)
	sp := mustPath(seedPath, depth, "seedPath")
	fp := mustPath(finalPath, depth, "finalPath")
	if err := trace.VerifyEndpoints(root, gens, seed, final, sp, fp); err != nil {
		panic("arena: " + err.Error())
	}

	h := runtime.ChainHeight()
	c := &Claim{
		ID:       len(claims) + 1,
		Proposer: caller.Address(),
		Seed:     seed,
		Final:    final,
		Gens:     gens,
		Root:     root,
		TraceURI: traceURI,
		Bond:     bond,
		OpenedAt: h,
		Deadline: h + window,
		Status:   StatusOpen,
	}
	// Both endpoints are already proven: a binary search can start at once.
	c.addReveal(0, trace.LeafHash(0, seed), sp)
	c.addReveal(gens, trace.LeafHash(gens, final), fp)
	claims = append(claims, c)
	totalLocked += bond
	openCount++
	chain.Emit("ClaimOpened",
		"id", strconv.Itoa(c.ID),
		"proposer", c.Proposer.String(),
		"gens", strconv.Itoa(gens),
		"root", root.Hex(),
		"bond", i64(bond),
		"deadline", i64(c.Deadline))
	return c.ID
}

// Challenge submits a one-step fraud proof against claim id.
//
//	gen          the generation whose transition is wrong (1..gens)
//	prevHex      the committed board at gen-1 (1024 hex chars)
//	prevPath     its Merkle path
//	claimedHex   the proposer's leaf at gen: either its 64-char hash, or the
//	             proposer's full board (1024 hex chars) to get a visual diff
//	claimedPath  its Merkle path
//
// The realm recomputes exactly one generation. A wrong challenge simply
// fails and changes nothing, so challengers need no bond.
func Challenge(cur realm, id int, gen int, prevHex, prevPath, claimedHex, claimedPath string) {
	rejectCoins()
	c := mustClaim(id)
	if c.Status != StatusOpen {
		panic("arena: claim is " + c.Status.String())
	}
	h := runtime.ChainHeight()
	if h > c.Deadline {
		panic("arena: challenge window closed at block " + i64(c.Deadline))
	}
	depth := trace.Depth(c.Gens)
	prev := mustBoard(prevHex, "prev")
	pp := mustPath(prevPath, depth, "prevPath")
	cp := mustPath(claimedPath, depth, "claimedPath")

	var claimedLeaf trace.Hash
	var claimedBoard life.Board
	hasBoard := false
	switch len(claimedHex) {
	case trace.HashHexLen:
		claimedLeaf = mustHash(claimedHex, "claimed")
	case life.HexLen:
		claimedBoard = mustBoard(claimedHex, "claimed")
		claimedLeaf = trace.LeafHash(gen, claimedBoard)
		hasBoard = true
	default:
		panic("arena: claimedHex must be a 64-char leaf hash or a 1024-char board")
	}

	computed, err := trace.VerifyFraud(c.Root, c.Gens, gen, prev, pp, claimedLeaf, cp)
	if err != nil {
		panic("arena: " + err.Error())
	}

	// Effects first: the claim leaves Open before any coin moves.
	winner := cur.Previous().Address()
	c.Status = StatusSlashed
	c.ClosedAt = h
	c.Challenger = winner
	c.FraudGen = gen
	c.Computed = computed
	c.ClaimedLeaf = claimedLeaf
	c.HasClaimed = hasBoard
	if hasBoard {
		c.DiffCount, c.DiffCells = sparseDiff(computed, claimedBoard)
	}
	totalLocked -= c.Bond
	slashedSum += c.Bond
	openCount--
	slashedCount++
	// Every request bond goes back to its watcher: they asked about a lie.
	who, amt := requestRefunds(c)
	c.clearPending()
	c.Escrow = nil

	// Interaction last.
	pay(cur, winner, c.Bond)
	for i := range who {
		pay(cur, who[i], amt[i])
	}
	chain.Emit("ClaimSlashed",
		"id", strconv.Itoa(c.ID),
		"challenger", winner.String(),
		"gen", strconv.Itoa(gen),
		"bond", i64(c.Bond))
}

// Finalize returns the bond to the proposer once the window has passed
// without a successful challenge. Anyone may call it; the coins always go
// to the proposer.
func Finalize(cur realm, id int) {
	rejectCoins()
	c := mustClaim(id)
	if c.Status != StatusOpen {
		panic("arena: claim is " + c.Status.String())
	}
	h := runtime.ChainHeight()
	if h <= c.Deadline {
		panic("arena: challenge window open until block " + i64(c.Deadline))
	}
	if c.Pending {
		panic("arena: leaf request for generation " + strconv.Itoa(c.PendingGen) + " is unanswered; reveal it or call SlashSilent after block " + i64(c.PendingDue))
	}
	c.Status = StatusFinalized
	c.ClosedAt = h
	totalLocked -= c.Bond
	openCount--
	finalCount++
	// An honest proposer answered every request: it keeps their bonds.
	earned := int64(len(c.Escrow)) * RequestBond
	reqLocked -= earned
	c.Escrow = nil

	pay(cur, c.Proposer, c.Bond+earned)
	chain.Emit("ClaimFinalized", "id", strconv.Itoa(c.ID), "bond", i64(c.Bond), "requestBonds", i64(earned))
}

// RequestLeaf asks the proposer of claim id to reveal the committed leaf of
// generation gen. Attach exactly RequestBond ugnot with -send. Only one
// request can be pending per claim; the proposer has RevealWindow blocks.
func RequestLeaf(cur realm, id int, gen int) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("arena: RequestLeaf must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != RequestBond {
		panic("arena: attach exactly " + i64(RequestBond) + "ugnot with -send")
	}
	c := mustClaim(id)
	if c.Status != StatusOpen {
		panic("arena: claim is " + c.Status.String())
	}
	h := runtime.ChainHeight()
	if h > c.Deadline {
		panic("arena: challenge window closed at block " + i64(c.Deadline))
	}
	if c.Pending {
		panic("arena: a request for generation " + strconv.Itoa(c.PendingGen) + " is pending until block " + i64(c.PendingDue))
	}
	if gen < 0 || gen > c.Gens {
		panic("arena: generation out of range")
	}
	if c.revealIndex(gen) >= 0 {
		panic("arena: generation " + strconv.Itoa(gen) + " is already revealed; read it with RevealedLeaf")
	}
	if c.Requests >= MaxRequests {
		panic("arena: request limit reached for this claim")
	}
	c.Pending = true
	c.PendingGen = gen
	c.PendingBy = caller.Address()
	c.PendingDue = h + RevealWindow
	c.Requests++
	reqLocked += RequestBond
	chain.Emit("LeafRequested",
		"id", strconv.Itoa(c.ID),
		"gen", strconv.Itoa(gen),
		"requester", caller.Address().String(),
		"due", i64(c.PendingDue))
}

// RevealLeaf answers the pending request of claim id: the committed leaf of
// generation gen and its Merkle path. Anyone holding the data may answer.
// The request bond stays in escrow until the claim closes. The challenge
// window stays open for at least RevealWindow more blocks.
func RevealLeaf(cur realm, id int, gen int, leafHex, pathHex string) {
	rejectCoins()
	c := mustClaim(id)
	if c.Status != StatusOpen {
		panic("arena: claim is " + c.Status.String())
	}
	if !c.Pending || c.PendingGen != gen {
		panic("arena: no pending request for generation " + strconv.Itoa(gen))
	}
	h := runtime.ChainHeight()
	if h > c.PendingDue {
		panic("arena: reveal window closed at block " + i64(c.PendingDue) + "; the claim can be slashed with SlashSilent")
	}
	leaf := mustHash(leafHex, "leaf")
	path := mustPath(pathHex, trace.Depth(c.Gens), "path")
	if !trace.VerifyLeaf(c.Root, leaf, gen, c.Gens, path) {
		panic("arena: leaf is not generation " + strconv.Itoa(gen) + " of the committed trace")
	}

	c.addReveal(gen, leaf, path)
	c.Escrow = append(c.Escrow, c.PendingBy)
	c.clearPending()
	if c.Deadline < h+RevealWindow {
		c.Deadline = h + RevealWindow
	}

	chain.Emit("LeafRevealed",
		"id", strconv.Itoa(c.ID),
		"gen", strconv.Itoa(gen),
		"leaf", leaf.Hex(),
		"deadline", i64(c.Deadline))
}

// SlashSilent slashes claim id when its pending leaf request was not
// answered in time. Anyone may call it; the bond goes to the watcher who
// made the request, and every request bond goes back to its watcher.
func SlashSilent(cur realm, id int) {
	rejectCoins()
	c := mustClaim(id)
	if c.Status != StatusOpen {
		panic("arena: claim is " + c.Status.String())
	}
	if !c.Pending {
		panic("arena: no pending leaf request")
	}
	h := runtime.ChainHeight()
	if h <= c.PendingDue {
		panic("arena: reveal window open until block " + i64(c.PendingDue))
	}

	requester, gen := c.PendingBy, c.PendingGen
	c.Status = StatusSlashed
	c.ClosedAt = h
	c.Challenger = requester
	c.FraudGen = gen
	c.Unavailable = true
	who, amt := requestRefunds(c)
	c.clearPending()
	c.Escrow = nil
	totalLocked -= c.Bond
	slashedSum += c.Bond
	openCount--
	slashedCount++

	pay(cur, requester, c.Bond)
	for i := range who {
		pay(cur, who[i], amt[i])
	}
	chain.Emit("ClaimSlashed",
		"id", strconv.Itoa(c.ID),
		"challenger", requester.String(),
		"gen", strconv.Itoa(gen),
		"bond", i64(c.Bond),
		"reason", "unavailable")
}

// RevealedLeaf returns a leaf proven on-chain for claim id:
// "leaf:<hex>;path:<hex>". Endpoints (0 and gens) are always available.
func RevealedLeaf(id int, gen int) string {
	c := mustClaim(id)
	i := c.revealIndex(gen)
	if i < 0 {
		panic("arena: generation " + strconv.Itoa(gen) + " is not revealed")
	}
	d := c.RevealData[i]
	return "leaf:" + life.EncodeHex([]byte(d[:32])) + ";path:" + life.EncodeHex([]byte(d[32:]))
}

// RevealedGens lists the generations revealed for claim id, comma-separated.
func RevealedGens(id int) string {
	c := mustClaim(id)
	out := ""
	for i, g := range c.RevealGens {
		if i > 0 {
			out += ","
		}
		out += strconv.Itoa(g)
	}
	return out
}

// PendingRequest describes the pending request of claim id:
// "gen:<n>;requester:<addr>;due:<block>", or "" when there is none.
func PendingRequest(id int) string {
	c := mustClaim(id)
	if !c.Pending {
		return ""
	}
	return "gen:" + strconv.Itoa(c.PendingGen) + ";requester:" + c.PendingBy.String() + ";due:" + i64(c.PendingDue)
}

// Bench runs gens full generations on-chain and keeps only a run counter.
// It exists so anyone can measure, with real gas numbers, what Falsis
// avoids: compare the gas of Bench(seed, N) with the gas of one Challenge.
func Bench(cur realm, seedHex string, gens int) int {
	rejectCoins()
	if gens < 1 || gens > trace.MaxGenerations {
		panic("arena: gens out of range")
	}
	b := life.StepN(mustBoard(seedHex, "seed"), gens)
	benchRuns++
	return b.Population()
}

// ---- read-only helpers for clients ----

// ClaimCount returns the number of claims ever opened.
func ClaimCount() int { return len(claims) }

// ClaimStatus returns "open", "slashed" or "final".
func ClaimStatus(id int) string { return mustClaim(id).Status.String() }

// ClaimInfo returns what a watcher must check its trace file against:
// "gens:<n>;root:<hex>;seed:<hex>;status:<s>;deadline:<block>;height:<block>".
func ClaimInfo(id int) string {
	c := mustClaim(id)
	return "gens:" + strconv.Itoa(c.Gens) + ";root:" + c.Root.Hex() + ";seed:" + c.Seed.Hex() +
		";status:" + c.Status.String() + ";deadline:" + i64(c.Deadline) + ";height:" + i64(runtime.ChainHeight())
}

// ClaimedBoard rebuilds the proposer's board at the fraud generation from
// the stored diff (exact when DiffCount <= MaxDiffStored).
func (c *Claim) ClaimedBoard() life.Board {
	b := c.Computed
	for _, i := range c.DiffCells {
		r, col := i/life.Size, i%life.Size
		b = b.Set(r, col, !b.Get(r, col))
	}
	return b
}

func sparseDiff(a, b life.Board) (int, []int) {
	d := a.Diff(b)
	n := d.Population()
	cells := []int{}
	for r := 0; r < life.Size && len(cells) < MaxDiffStored; r++ {
		if d[r] == 0 {
			continue
		}
		for col := 0; col < life.Size && len(cells) < MaxDiffStored; col++ {
			if d.Get(r, col) {
				cells = append(cells, r*life.Size+col)
			}
		}
	}
	return n, cells
}

// TotalLocked returns the sum of bonds held for open claims.
func TotalLocked() int64 { return totalLocked }

// RequestsLocked returns the request bonds the realm holds: pending requests
// plus the escrow of answered ones.
func RequestsLocked() int64 { return reqLocked }

// ---- internals ----

// requestRefunds lists every request bond held for claim c (escrow plus the
// pending request), merged per watcher in first-request order, and removes
// their total from reqLocked. The caller clears the pending request and c.Escrow and
// pays the amounts.
func requestRefunds(c *Claim) ([]address, []int64) {
	var who []address
	var amt []int64
	add := func(a address) {
		for i := range who {
			if who[i] == a {
				amt[i] += RequestBond
				return
			}
		}
		who = append(who, a)
		amt = append(amt, RequestBond)
	}
	for _, a := range c.Escrow {
		add(a)
	}
	if c.Pending {
		add(c.PendingBy)
	}
	for _, v := range amt {
		reqLocked -= v
	}
	return who, amt
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// rejectCoins refuses coins on calls that do not take any, so nothing can
// get stuck in the realm outside the bond accounting.
func rejectCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("arena: this call takes no coins; remove -send")
	}
}

func exactBond(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("arena: attach the bond as a single ugnot amount with -send")
	}
	if sent[0].Amount < MinBond {
		panic("arena: bond must be at least " + i64(MinBond) + "ugnot")
	}
	return sent[0].Amount
}

func mustClaim(id int) *Claim {
	if id < 1 || id > len(claims) {
		panic("arena: no claim #" + strconv.Itoa(id))
	}
	return claims[id-1]
}

func mustBoard(s, what string) life.Board {
	b, err := life.FromHex(s)
	if err != nil {
		panic("arena: " + what + ": " + err.Error())
	}
	return b
}

func mustHash(s, what string) trace.Hash {
	h, err := trace.ParseHash(s)
	if err != nil {
		panic("arena: " + what + ": " + err.Error())
	}
	return h
}

func mustPath(s string, depth int, what string) []trace.Hash {
	p, err := trace.ParsePath(s, depth)
	if err != nil {
		panic("arena: " + what + ": " + err.Error())
	}
	return p
}

// validURI accepts a short http(s) or ipfs link made only of characters that
// cannot break out of markdown when rendered.
func validURI(s string) bool {
	if len(s) == 0 || len(s) > MaxURILen {
		return false
	}
	if !(hasPrefix(s, "https://") || hasPrefix(s, "http://") || hasPrefix(s, "ipfs://")) {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
			ch == ':' || ch == '/' || ch == '.' || ch == '_' || ch == '~' || ch == '-' ||
			ch == '%' || ch == '?' || ch == '&' || ch == '=' || ch == '#' || ch == '+'
		if !ok {
			return false
		}
	}
	return true
}

func hasPrefix(s, p string) bool { return len(s) >= len(p) && s[:len(p)] == p }

func i64(v int64) string { return strconv.FormatInt(v, 10) }
