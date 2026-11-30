// Package arisan implements a rotating savings circle ("arisan") as a Gno realm.
//
// An arisan is the Indonesian community savings circle: a group agrees on a
// fixed contribution per round; every round each member contributes, and one
// member — who has not won yet — takes the whole pot. Over the circle's life
// every member wins exactly once. This realm enforces that on-chain.
//
// State machine per circle:
//   open     — collecting members (creator is member #1)
//   active   — full; rounds run (contribute -> reveal -> settle -> next round)
//   complete — every (remaining) member has won once
//   cancelled — dropped below 2 members after a stall expiry; round refunded
//
// Money: contributions are native ugnot, sent with the Contribute call. The
// pot is paid to the round winner from the realm by SettleRound. There is no
// admin backdoor: the creator cannot touch the pot, and anyone may call
// SettleRound once a round is fully paid AND fully revealed.
//
// Winner selection (v2, commit–reveal — replaces the v1 height hash):
// each Contribute carries a commitment = sha256hex(memberAddress + ":" +
// secret) for a secret the member keeps off-chain. Once every member has
// paid, the round enters its reveal phase; the winner seed is
// sha256(circle id | round | every member's revealed secret, in member
// order) mod the not-yet-won members. The outcome is therefore fixed the
// moment the last secret is revealed, is identical at every settle height,
// and cannot be computed by anyone before all secrets are revealed. The
// only residual bias is abort: a member who dislikes the (to them,
// computable-after-their-own-reveal) outcome can withhold their reveal —
// which the reveal deadline below punishes with expulsion, once, after
// which they are out of the circle. No oracle, no randomness service.
//
// Stall protection (v2): each phase of a round has a block deadline
// (contributeTimeoutBlocks from the round's start height;
// revealTimeoutBlocks from the height the round became fully paid). Once
// a deadline passes with the phase incomplete, anyone may call
// ExpireRound: members who failed to contribute (resp. reveal) are kicked
// out of the circle, the round's contributions are refunded to everyone
// who played their part, and the round restarts with the remaining
// members. If fewer than 2 members remain the circle is cancelled
// (refunds still paid). A kicked member keeps pots they already won but
// forfeits all future rounds — past pots were paid from earlier rounds'
// contributions and cannot be clawed back; that is the honest cost model
// of any kick mechanism, and the alternative (a permanently locked round)
// is strictly worse for everyone else.
//
// Abort economics (panel-hardened): a member who withholds their REVEAL
// does not get their contribution back while the circle continues — it
// is forfeited into the restarted round's pot. Withholding is the one
// move that could otherwise veto a known outcome (the last revealer can
// compute the winner before revealing), so it is priced at one full
// contribution plus expulsion, and it only buys a re-roll with fresh
// secrets, never a chosen winner. A member who simply never contributes
// paid nothing that round, so expulsion is the only available penalty;
// a past winner defecting that way keeps their (already settled) pot —
// the classic arisan trust assumption, stated plainly rather than
// hidden. (On cancellation/completion there is no future pot to
// protect, so forfeits are refunded with everyone else's money.)
//
// API (exported, called via `gnokey maketx call`):
//   CreateCircle(name, contribution, maxMembers) string — returns circle id
//   JoinCircle(id)
//   Contribute(id, commitment)  — payable, exactly `contribution` ugnot,
//                                 ugnot only; commitment is the sha256 hex
//                                 of "<your address>:<your secret>"
//   Reveal(id, secret)          — after the round is fully paid
//   SettleRound(id) string      — returns winner address; advances the round
//   ExpireRound(id) string      — after a phase deadline; kicks + refunds
//   GetCircle(id) string        — human-readable summary (qeval-friendly)
//   ListCircles() string        — summary of all circles
//   Render(path) string         — gnoweb page
//
// v2 changes vs the deployed v1 (see ../M1-LOG.md §4 for the panel record):
//   H1 winner-order steering — FIXED by commit–reveal (above).
//   H2 permanent stall       — FIXED by phase deadlines + ExpireRound.
//   Minor: foreign denoms sent with a contribution were silently trapped
//   in v1 — the Contribute wrapper now rejects any non-ugnot coin, so the
//   transaction reverts and the sender keeps their coins.
//
// Toolchain: gno v1.8.0 (official release tree, GNOROOT ~/.gno/gno-1.8.0).
// The treasury dependency (gno.land/p/nt/treasury/v0) resolves locally
// from the lane's vendored deps/ workspace for tests, and from the chain
// itself when deployed.
package arisan

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/nt/treasury/v0"
)

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const (
	// contributeTimeoutBlocks is how long a round waits for every member
	// to contribute, counted from the round's start height. Onyx blocks
	// are ~4s, so 600 blocks ≈ 40 minutes — long enough for a community
	// circle to gather, short enough that a stalled round frees its
	// funds the same day.
	contributeTimeoutBlocks = int64(600)
	// revealTimeoutBlocks is how long a fully-paid round waits for every
	// member to reveal their secret, counted from the height the round
	// became fully paid.
	revealTimeoutBlocks = int64(600)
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
	Paid          map[int][]address          // round -> members who paid this round
	Commits       map[int]map[address]string // round -> member -> commitment hex
	Reveals       map[int]map[address]string // round -> member -> revealed secret
	Winners       []address                  // includes ex-members kicked after winning
	Bonus         int64                      // forfeited contributions carried into the next settled pot
	Status        string                     // "open" | "active" | "complete" | "cancelled"
	CreatedHeight int64
	RoundStart    int64 // height the current round started (activation / last settle / last expiry)
	FullyPaidAt   int64 // height the current round became fully paid; 0 while unpaid
}

// refund is one repayment owed by an ExpireRound state transition. The
// exported wrapper performs the actual treasury sends so the transition
// stays unit-testable.
type refund struct {
	To     address
	Amount int64
}

var (
	circles   map[string]*Circle
	circleIDs []string
	nextID    int
	tr        *treasury.Treasury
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
	c := newCircle(caller, name, contribution, maxMembers, runtime.ChainHeight())
	circles[c.ID] = c
	circleIDs = append(circleIDs, c.ID)
	return c.ID
}

// JoinCircle adds the caller to an open circle. The circle activates
// (round 1 starts) as soon as it reaches maxMembers.
func JoinCircle(cur realm, id string) {
	caller := cur.Previous().Address()
	c := mustCircle(id)
	joinCircle(c, caller, runtime.ChainHeight())
}

// Contribute pays the caller's share for the current round and records
// their winner-seed commitment. The call must carry exactly the circle's
// contribution in ugnot (via -send) and nothing else: any foreign denom
// in the send envelope rejects the whole transaction, so stray coins are
// never trapped in the realm (v1 absorbed them silently).
// commitment = sha256hex("<caller address>:<secret>"); keep the secret
// until the reveal phase.
func Contribute(cur realm, id string, commitment string) {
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
	assertOnlyUgnot(sent)
	c := mustCircle(id)
	contribute(c, caller, sent.AmountOf("ugnot"), commitment, runtime.ChainHeight())
}

// Reveal discloses the secret behind the caller's commitment for the
// current round. Possible only once every member has contributed.
func Reveal(cur realm, id string, secret string) {
	caller := cur.Previous().Address()
	c := mustCircle(id)
	reveal(c, caller, secret)
}

// SettleRound pays the round pot to the winner and advances the round.
// Callable by anyone once every member has paid AND revealed. The winner
// depends only on the revealed secrets — never on the height at which
// this is called — so settle timing cannot steer the outcome.
// Returns the winner's address.
func SettleRound(cur realm, id string) string {
	c := mustCircle(id)
	height := runtime.ChainHeight()
	winner, pot := settleRound(c, height)
	payOut(cur, winner, pot)
	return string(winner)
}

// ExpireRound resolves a stalled round after its phase deadline:
// members who did not contribute (resp. reveal) in time are kicked out,
// every contribution made for the stalled round is refunded, and the
// round restarts with the remaining members (or the circle is cancelled
// if fewer than 2 remain). Callable by anyone; the outcome is fully
// determined by on-chain state, so the caller gains nothing.
// Returns a human-readable summary of what happened.
func ExpireRound(cur realm, id string) string {
	c := mustCircle(id)
	height := runtime.ChainHeight()
	kicked, refunds, forfeited := expireRound(c, height)
	for _, r := range refunds {
		payOut(cur, r.To, r.Amount)
	}
	out := "round " + strconv.Itoa(c.Round) + " expired: kicked "
	if len(kicked) == 0 {
		out += "none"
	}
	for i, k := range kicked {
		if i > 0 {
			out += ", "
		}
		out += string(k)
	}
	out += "; refunded " + strconv.Itoa(len(refunds)) + " payment(s)"
	if forfeited > 0 {
		out += "; forfeited " + strconv.FormatInt(forfeited, 10) + " ugnot into the next pot"
	}
	out += "; status: " + c.Status
	return out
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

func newCircle(creator address, name string, contribution int64, maxMembers int, height int64) *Circle {
	id := "ARS-" + strconv.Itoa(nextID)
	nextID++
	return &Circle{
		ID:            id,
		Name:          name,
		Creator:       creator,
		Contribution:  contribution,
		MaxMembers:    maxMembers,
		Members:       []address{creator},
		Round:         0,
		Paid:          make(map[int][]address),
		Commits:       make(map[int]map[address]string),
		Reveals:       make(map[int]map[address]string),
		Winners:       []address{},
		Status:        "open",
		CreatedHeight: height,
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

func (c *Circle) hasRevealed(round int, a address) bool {
	_, ok := c.Reveals[round][a]
	return ok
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

func (c *Circle) allRevealed() bool {
	if !c.allPaid() {
		return false
	}
	for _, m := range c.Members {
		if !c.hasRevealed(c.Round, m) {
			return false
		}
	}
	return true
}

// allMembersWon reports whether every current member has won a round.
// (Winners may also list ex-members kicked after winning; completion is
// judged on the members who remain.)
func (c *Circle) allMembersWon() bool {
	if len(c.Members) == 0 {
		return false
	}
	for _, m := range c.Members {
		if !c.hasWon(m) {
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

func joinCircle(c *Circle, caller address, height int64) {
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
		c.RoundStart = height
	}
}

// commitmentFor computes the commitment a member must submit with their
// contribution for the given secret: sha256hex("<address>:<secret>").
// Binding the address in prevents one member from replaying another's
// commitment (they could never reveal against it, but the binding makes
// each commitment uniquely the owner's).
func commitmentFor(a address, secret string) string {
	sum := sha256.Sum256([]byte(string(a) + ":" + secret))
	return hex.EncodeToString(sum[:])
}

func contribute(c *Circle, caller address, sentUgnot int64, commitment string, height int64) {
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
	if len(commitment) != 64 {
		panic("commitment must be a sha256 hex string (64 chars)")
	}
	if _, err := hex.DecodeString(commitment); err != nil {
		panic("commitment must be hex")
	}
	c.Paid[c.Round] = append(c.Paid[c.Round], caller)
	if c.Commits[c.Round] == nil {
		c.Commits[c.Round] = make(map[address]string)
	}
	c.Commits[c.Round][caller] = commitment
	if c.allPaid() {
		c.FullyPaidAt = height
	}
}

func reveal(c *Circle, caller address, secret string) {
	if c.Status != "active" {
		panic("circle is not active")
	}
	if !c.isMember(caller) {
		panic("not a member of this circle")
	}
	if !c.allPaid() {
		panic("round is not fully paid yet")
	}
	if !c.hasPaid(c.Round, caller) {
		panic("did not contribute this round")
	}
	if c.hasRevealed(c.Round, caller) {
		panic("already revealed this round")
	}
	if commitmentFor(caller, secret) != c.Commits[c.Round][caller] {
		panic("secret does not match commitment")
	}
	if c.Reveals[c.Round] == nil {
		c.Reveals[c.Round] = make(map[address]string)
	}
	c.Reveals[c.Round][caller] = secret
}

// settleRound picks the winner and advances the round state, returning
// the winner and the pot to pay them.
// The pot payment itself lives in payOut (chain side) so this pure
// transition is unit-testable without a realm value; the exported
// SettleRound calls settleRound + payOut in one transaction, so a
// failed payment reverts the state change too.
// The pot is contribution * members (everyone paid — enforced by
// allPaid) plus any forfeited contributions carried in c.Bonus, which
// this settle consumes exactly once.
// The height argument no longer influences the winner at all; it only
// stamps the next round's start height for the stall deadline.
func settleRound(c *Circle, height int64) (address, int64) {
	if c.Status != "active" {
		panic("circle is not active")
	}
	if !c.allPaid() {
		panic("not all members have contributed this round")
	}
	if !c.allRevealed() {
		panic("not all members have revealed this round")
	}
	eligible := c.eligibleWinners()
	if len(eligible) == 0 {
		panic("no eligible winners (circle should be complete)")
	}
	winner := pickWinner(c, eligible)
	pot := c.Contribution*int64(len(c.Members)) + c.Bonus

	c.Winners = append(c.Winners, winner)
	c.Bonus = 0
	c.FullyPaidAt = 0
	if c.allMembersWon() {
		c.Status = "complete"
	} else {
		c.Round++
		c.RoundStart = height
	}
	return winner, pot
}

// pickWinner derives the winner from the revealed secrets only:
// sha256(circle id | round | every member's secret, in member order),
// first 8 bytes as a big-endian uint64, modulo the eligible members.
// Every member's secret feeds the seed — including past winners, who
// still contribute (and so still commit/reveal) every round.
func pickWinner(c *Circle, eligible []address) address {
	material := c.ID + "|" + strconv.Itoa(c.Round)
	for _, m := range c.Members {
		material += "|" + c.Reveals[c.Round][m]
	}
	sum := sha256.Sum256([]byte(material))
	var n uint64
	for i := 0; i < 8; i++ {
		n = n<<8 | uint64(sum[i])
	}
	return eligible[int(n%uint64(len(eligible)))]
}

// expireRound resolves a stalled round. It mutates state and returns
// who was kicked, who must be refunded (and how much), and how much was
// forfeited into the next pot; the exported wrapper performs the
// refunds through the treasury, so a failed refund reverts everything.
//
// Contribute-phase stall (not all paid, past contribute deadline):
// non-payers are kicked; payers are refunded; the round restarts.
// Reveal-phase stall (all paid, not all revealed, past reveal deadline):
// the round is void (its outcome can never be computed). Revealers are
// refunded; non-revealers are kicked AND forfeit their contribution —
// while the circle continues it is carried into the restarted round's
// pot (c.Bonus), pricing the one move that could veto a known outcome.
// After the kick: fewer than 2 members -> cancelled; all remaining
// members already won -> complete; otherwise the same round restarts
// with a fresh deadline. On a terminal state (cancelled/complete) there
// is no future pot to protect, so forfeits and any carried bonus are
// paid out to the refund recipients instead of being trapped.
func expireRound(c *Circle, height int64) (kicked []address, refunds []refund, forfeited int64) {
	if c.Status != "active" {
		panic("circle is not active")
	}
	kicked = []address{}
	refunds = []refund{}
	forfeited = 0
	if !c.allPaid() {
		if height <= c.RoundStart+contributeTimeoutBlocks {
			panic("contribute deadline has not passed yet")
		}
		for _, m := range c.Members {
			if c.hasPaid(c.Round, m) {
				refunds = append(refunds, refund{m, c.Contribution})
			} else {
				kicked = append(kicked, m)
			}
		}
	} else if !c.allRevealed() {
		if height <= c.FullyPaidAt+revealTimeoutBlocks {
			panic("reveal deadline has not passed yet")
		}
		for _, m := range c.Members {
			if c.hasRevealed(c.Round, m) {
				refunds = append(refunds, refund{m, c.Contribution})
			} else {
				kicked = append(kicked, m)
				forfeited += c.Contribution
			}
		}
	} else {
		panic("round is fully revealed; settle it instead of expiring it")
	}
	if len(kicked) == 0 {
		panic("nothing to expire")
	}

	kickSet := make(map[address]bool)
	for _, k := range kicked {
		kickSet[k] = true
	}
	remaining := []address{}
	for _, m := range c.Members {
		if !kickSet[m] {
			remaining = append(remaining, m)
		}
	}
	c.Members = remaining

	// The stalled round's records are wiped: its contributions are being
	// refunded, its commitments can never be revealed into a result.
	delete(c.Paid, c.Round)
	delete(c.Commits, c.Round)
	delete(c.Reveals, c.Round)
	c.FullyPaidAt = 0

	if len(c.Members) < 2 {
		c.Status = "cancelled"
	} else if c.allMembersWon() {
		c.Status = "complete"
	} else {
		c.RoundStart = height
	}

	if c.Status == "active" {
		// Circle continues: forfeits ride into the restarted round's pot.
		c.Bonus += forfeited
	} else {
		// Terminal: pay the forfeits and any carried bonus out to the
		// refund recipients (the kicked members if nobody is being
		// refunded) — value is never left trapped in a dead circle.
		pool := forfeited + c.Bonus
		c.Bonus = 0
		forfeited = 0
		if pool > 0 {
			if len(refunds) == 0 {
				for _, k := range kicked {
					refunds = append(refunds, refund{k, 0})
				}
			}
			share := pool / int64(len(refunds))
			rem := pool % int64(len(refunds))
			for i := range refunds {
				refunds[i].Amount += share
			}
			refunds[0].Amount += rem
		}
	}
	return kicked, refunds, forfeited
}

// assertOnlyUgnot rejects a send envelope containing any coin other than
// ugnot. Called by the Contribute wrapper before any state change; the
// panic reverts the transaction, so foreign coins stay with the sender
// instead of being trapped in the realm (the v1 behaviour).
func assertOnlyUgnot(sent chain.Coins) {
	for _, coin := range sent {
		if coin.Denom != "ugnot" {
			panic("only ugnot is accepted; remove the " + coin.Denom + " from the send")
		}
	}
}

// payOut sends `amount` ugnot from this realm to `to`.
// Verified against treasury v0: Send(idx, cur, payment) dispatches to the
// coins banker, which requires cur to be this realm's own live frame and
// cur.Address() to equal the owner registered in init.
func payOut(cur realm, to address, amount int64) {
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
	if c.Status == "active" {
		out += "terbayar ronde ini: " + strconv.Itoa(len(c.Paid[c.Round])) + "/" + strconv.Itoa(len(c.Members))
		if c.allPaid() {
			out += " | terungkap: " + strconv.Itoa(len(c.Reveals[c.Round])) + "/" + strconv.Itoa(len(c.Members))
		}
		out += "\n"
	}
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
