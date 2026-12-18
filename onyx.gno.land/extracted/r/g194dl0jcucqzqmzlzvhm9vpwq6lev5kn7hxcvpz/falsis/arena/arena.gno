// Package arena is Falsis — Life Arena.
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
}

var (
	claims      []*Claim
	totalLocked int64 // sum of bonds of open claims (solvency invariant)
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

	// Interaction last.
	pay(cur, winner, c.Bond)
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
	c.Status = StatusFinalized
	c.ClosedAt = h
	totalLocked -= c.Bond
	openCount--
	finalCount++

	pay(cur, c.Proposer, c.Bond)
	chain.Emit("ClaimFinalized", "id", strconv.Itoa(c.ID), "bond", i64(c.Bond))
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

// ---- internals ----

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
