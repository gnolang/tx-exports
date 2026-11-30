// Package arisan implements a rotating savings circle ("arisan") as a Gno realm.
//
// An arisan is the Indonesian community savings circle: a group agrees on a
// fixed contribution per round; every round each member contributes, and one
// member — who has not won yet — takes the whole pot. Over the circle's life
// every member wins exactly once. This realm enforces that on-chain.
//
// State machine per circle:
//   open     — collecting members (creator is member #1)
//   active   — full; rounds run (contribute -> settle -> next round)
//   complete — every member has won once
//
// Money: contributions are native ugnot, sent with the Contribute call. The
// pot is paid to the round winner from the realm by SettleRound. There is no
// admin backdoor: the creator cannot touch the pot, and anyone may call
// SettleRound once a round is fully paid.
//
// Winner selection is deterministic: FNV-1a over circle id + round + block
// height, modulo the not-yet-won members. No oracle, no randomness service.
//
// API (exported, called via `gnokey maketx call`):
//   CreateCircle(name, contribution, maxMembers) string — returns circle id
//   JoinCircle(id)
//   Contribute(id)              — payable, exactly `contribution` ugnot
//   SettleRound(id) string      — returns winner address; advances the round
//   GetCircle(id) string        — human-readable summary (qeval-friendly)
//   ListCircles() string        — summary of all circles
//   Render(path) string         — gnoweb page
//
// STATUS (29 Nov 2026): M0 toolchain DONE. gno v1.8.0 installed via the
// official installer (prebuilt binaries in ~/.gno/bin; GNOROOT
// ~/.gno/gno-1.8.0, the official release tree). The realm was ported from
// the old `std` API to the v1.8.0 `chain` family:
//   caller identity  std.GetOrigCaller()  -> cur.Previous().Address()
//   sent coins       std.GetOrigSend()    -> unsafe.OriginSend()
//   block height     std.GetHeight()      -> runtime.ChainHeight()
//   realm address    runtime.CurrentRealm() (gone) -> cur.Address() in
//                    init(cur realm)
//   banker           banker.NewBanker(type) -> banker.NewBanker(type, cur)
// `gno test .` compiles and all 6 tests pass (see ../DOSSIER.md §7).
// The treasury dependency (gno.land/p/nt/treasury/v0) resolves locally
// from the official v1.8.0 release tree — no network fetch.
package arisan

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/nt/treasury/v0"
)

// ---------------------------------------------------------------------------
// Types & state
// ---------------------------------------------------------------------------

// Circle is one arisan group.
type Circle struct {
	ID            string
	Name          string
	Creator       address
	Contribution  int64 // ugnot per member per round
	MaxMembers    int
	Members       []address
	Round         int // current round, 1-based; 0 while open
	Paid          map[int][]address // round -> members who paid this round
	Winners       []address
	Status        string // "open" | "active" | "complete"
	CreatedHeight int64
}

var (
	circles  map[string]*Circle
	circleIDs []string
	nextID   int
	tr       *treasury.Treasury
)

func init(cur realm) {
	circles = make(map[string]*Circle)
	circleIDs = []string{}
	nextID = 1

	// Treasury: this realm holds the pots and pays winners in ugnot.
	// v1.8.0 pattern, verified against the official example realm
	// examples/gno.land/r/gov/dao/treasury/v0: init receives this realm's
	// own `cur`; cur.Address() is the treasury owner (this realm) and
	// cur.PkgPath() is the treasury path. The banker is minted from cur —
	// banker.NewBanker takes the realm value as its capability argument.
	cb, err := treasury.NewCoinsBankerWithOwner(
		cur.Address(),
		banker.NewBanker(banker.BankerTypeRealmSend, cur),
	)
	if err != nil {
		panic(err)
	}
	tr, err = treasury.New(
		[]treasury.Banker{cb},
		cur.PkgPath(),
	)
	if err != nil {
		panic(err)
	}
}

// ---------------------------------------------------------------------------
// Exported API (cross-realm entry points)
// ---------------------------------------------------------------------------

// CreateCircle starts a new arisan. The creator becomes member #1.
// contribution is in ugnot (min 100_000 = 0.1 GNOT); maxMembers is 2..50.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int) string {
	caller := cur.Previous().Address()
	if strings.TrimSpace(name) == "" {
		panic("name must not be empty")
	}
	if contribution < 100000 {
		panic("contribution too small (min 100000 ugnot)")
	}
	if maxMembers < 2 || maxMembers > 50 {
		panic("maxMembers must be 2..50")
	}
	c := newCircle(caller, name, contribution, maxMembers)
	circles[c.ID] = c
	circleIDs = append(circleIDs, c.ID)
	return c.ID
}

// JoinCircle adds the caller to an open circle. The circle activates
// (round 1 starts) as soon as it reaches maxMembers.
func JoinCircle(cur realm, id string) {
	caller := cur.Previous().Address()
	c := mustCircle(id)
	joinCircle(c, caller)
}

// Contribute pays the caller's share for the current round. The call must
// carry exactly the circle's contribution in ugnot (via -send).
func Contribute(cur realm, id string) {
	// Payment verification reads the tx-level send envelope
	// (unsafe.OriginSend). Per the chain/runtime/unsafe rules that is
	// only sound for a direct user call — an intermediate realm could
	// otherwise pre-consume the envelope — so assert exactly that.
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("contribute must be called directly by a user")
	}
	caller := cur.Previous().Address()
	sent := unsafe.OriginSend()
	c := mustCircle(id)
	contribute(c, caller, sent.AmountOf("ugnot"))
}

// SettleRound pays the round pot to the winner and advances the round.
// Callable by anyone once every member has paid this round.
// Returns the winner's address.
func SettleRound(cur realm, id string) string {
	c := mustCircle(id)
	height := runtime.ChainHeight()
	winner := settleRound(c, height)
	pot := c.Contribution * int64(len(c.Members))
	payWinner(cur, winner, pot)
	return string(winner)
}

// GetCircle returns a one-block summary of a circle (qeval-friendly).
func GetCircle(_ realm, id string) string {
	return mustCircle(id).summary()
}

// ListCircles returns a summary of every circle, newest last.
func ListCircles(_ realm) string {
	if len(circleIDs) == 0 {
		return "No arisan circles yet. Create one with CreateCircle."
	}
	out := ""
	for _, id := range circleIDs {
		out += circles[id].summary() + "\n"
	}
	return out
}

// Render is the gnoweb page for the realm.
func Render(path string) string {
	out := "# Arisan — rotating savings circles on Gno\n\n"
	out += "Setiap anggota setor iuran tetap tiap ronde; tiap ronde satu anggota "
	out += "yang belum pernah menang membawa pulang seluruh pot. "
	out += "Semua anggota menang tepat satu kali.\n\n"
	if len(circleIDs) == 0 {
		return out + "No arisan circles yet. Create one with CreateCircle."
	}
	for _, id := range circleIDs {
		out += circles[id].summary() + "\n"
	}
	return out
}

// ---------------------------------------------------------------------------
// Logic (unexported helpers — unit-tested directly in arisan_test.gno)
// ---------------------------------------------------------------------------

func newCircle(creator address, name string, contribution int64, maxMembers int) *Circle {
	id := "ARS-" + strconv.Itoa(nextID)
	nextID++
	return &Circle{
		ID:           id,
		Name:         name,
		Creator:      creator,
		Contribution: contribution,
		MaxMembers:   maxMembers,
		Members:      []address{creator},
		Round:        0,
		Paid:         make(map[int][]address),
		Winners:      []address{},
		Status:       "open",
	}
}

func mustCircle(id string) *Circle {
	c, ok := circles[id]
	if !ok {
		panic("unknown circle: " + id)
	}
	return c
}

func (c *Circle) isMember(a address) bool {
	for _, m := range c.Members {
		if m == a {
			return true
		}
	}
	return false
}

func (c *Circle) hasWon(a address) bool {
	for _, w := range c.Winners {
		if w == a {
			return true
		}
	}
	return false
}

func (c *Circle) hasPaid(round int, a address) bool {
	for _, p := range c.Paid[round] {
		if p == a {
			return true
		}
	}
	return false
}

func (c *Circle) allPaid() bool {
	if c.Status != "active" {
		return false
	}
	for _, m := range c.Members {
		if !c.hasPaid(c.Round, m) {
			return false
		}
	}
	return true
}

// eligibleWinners are members who have not won a round yet.
func (c *Circle) eligibleWinners() []address {
	out := []address{}
	for _, m := range c.Members {
		if !c.hasWon(m) {
			out = append(out, m)
		}
	}
	return out
}

func joinCircle(c *Circle, caller address) {
	if c.Status != "open" {
		panic("circle is not open for joining")
	}
	if c.isMember(caller) {
		panic("already a member")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}
	c.Members = append(c.Members, caller)
	if len(c.Members) == c.MaxMembers {
		c.Status = "active"
		c.Round = 1
	}
}

func contribute(c *Circle, caller address, sentUgnot int64) {
	if c.Status != "active" {
		panic("circle is not active")
	}
	if !c.isMember(caller) {
		panic("not a member of this circle")
	}
	if c.hasPaid(c.Round, caller) {
		panic("already contributed this round")
	}
	if sentUgnot != c.Contribution {
		panic("must send exactly the contribution amount")
	}
	c.Paid[c.Round] = append(c.Paid[c.Round], caller)
}

// settleRound picks the winner and advances the round state.
// The pot payment itself lives in payWinner (chain side) so this pure
// transition is unit-testable without a realm value; the exported
// SettleRound calls settleRound + payWinner in one transaction, so a
// failed payment reverts the state change too.
// The pot is contribution * members (everyone paid — enforced by allPaid).
func settleRound(c *Circle, height int64) address {
	if c.Status != "active" {
		panic("circle is not active")
	}
	if !c.allPaid() {
		panic("not all members have contributed this round")
	}
	eligible := c.eligibleWinners()
	if len(eligible) == 0 {
		panic("no eligible winners (circle should be complete)")
	}
	winner := pickWinner(c, height, eligible)

	c.Winners = append(c.Winners, winner)
	if len(c.Winners) == len(c.Members) {
		c.Status = "complete"
	} else {
		c.Round++
	}
	return winner
}

// pickWinner is deterministic: FNV-1a over circle id + round + block height.
func pickWinner(c *Circle, height int64, eligible []address) address {
	seed := c.ID + "|" + strconv.Itoa(c.Round) + "|" + strconv.FormatInt(height, 10)
	return eligible[int(fnv64(seed)%uint64(len(eligible)))]
}

func fnv64(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

// payWinner sends `amount` ugnot from this realm to the winner.
// Verified against treasury v0: Send(idx, cur, payment) dispatches to the
// coins banker, which requires cur to be this realm's own live frame and
// cur.Address() to equal the owner registered in init.
func payWinner(cur realm, to address, amount int64) {
	p := treasury.NewCoinsPayment(
		chain.Coins{{Denom: "ugnot", Amount: amount}},
		to,
	)
	if err := tr.Send(0, cur, p); err != nil {
		panic(err)
	}
}

// summary renders one circle as text.
func (c *Circle) summary() string {
	out := "## " + c.ID + " — " + c.Name + " [" + c.Status + "]\n"
	out += "iuran: " + strconv.FormatInt(c.Contribution, 10) + " ugnot | "
	out += "anggota: " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " | "
	out += "ronde: " + strconv.Itoa(c.Round) + " | "
	out += "pemenang: " + strconv.Itoa(len(c.Winners)) + "\n"
	out += "members: "
	for i, m := range c.Members {
		if i > 0 {
			out += ", "
		}
		out += string(m)
		if c.hasWon(m) {
			out += " (menang)"
		}
	}
	out += "\n"
	return out
}
