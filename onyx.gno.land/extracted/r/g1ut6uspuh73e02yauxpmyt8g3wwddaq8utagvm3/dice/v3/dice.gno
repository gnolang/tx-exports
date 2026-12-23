// Realm dice is a dice game that can be sold as a whole: its control, its
// bankroll and its rules. TEST TOKENS ONLY.
//
// Ownership lives in r/deeds. This realm registers itself there at deployment
// and asks deeds before every privileged action, so selling the deed sells the
// game. It knows nothing about any marketplace.
//
// # A round
//
// The house opens a round by publishing the SHA-256 commitment of a secret.
// While the round is open, a player picks a target from 2 to 95, stakes coins
// and adds a seed of their own. The roll is 0..99 and the player wins if it is
// below the target. After the round closes the house reveals the secret, and
// each roll follows from the secret, the player's seed and the player, so anyone
// can check it. It does not depend on the order of bets, which the house could
// influence. Two bets by one player in one round with the same seed roll the
// same. If the house does not reveal in time, every bet of the round is paid as a
// win.
//
//	commitment = hex(sha256("cosmicbull/dice|" + secret))         secret: 64 lowercase hex characters
//	roll       = first 8 bytes, big endian, of sha256(secret "|" seed "|" player) mod 100
//
// # Money
//
// The most a bet can pay is RESERVED when it is placed, and a new bet is refused
// if it would put too much of the free bankroll at risk. The owner can withdraw
// only what is not reserved, and nothing while a round is taking bets. What is
// reserved is reported to deeds, so a marketplace can see it.
//
//	NetTreasury = Held - Reserved
//
// While a round takes bets its terms are fixed: no withdrawal and no change of rules.
//
// A bet that LOST also stays reserved until someone settles it. [SettleMany] does
// that for up to 50 bets at once, and pays the winners among them. Settling removes
// the bet from storage, and the chain returns its storage deposit to whoever
// settles, not to the player who paid it. The first settlements ever get little or
// nothing back, because the list of results is still growing.
//
// # A sale
//
// While the deed is consigned no bet is accepted and nothing can be withdrawn,
// so what a buyer inspects is what a buyer gets: only old bets can still settle,
// and each was reserved in full, so NetTreasury can rise but not fall. The
// seller knows the secrets of rounds they opened, so a round accepts bets only
// in the epoch that opened it; the buyer starts with a secret of their own. The
// payout table in force is sold with the game: see [LivePayouts].
//
// Rounds from before the sale still need THE SELLER'S secret. If the seller keeps
// it, every bet of those rounds is paid as a win, out of what was reserved. A buyer
// who wants none of that waits until [Unsettled] is 0.
//
// # Trust that remains
//
// USE A LONG RANDOM SEED, NEW FOR EVERY BET. The house picks its secret before the
// round opens; if it can guess your seed, it can pick a secret that makes you lose.
//
// Whoever holds a round's secret knows its rolls in advance. They cannot change
// a roll once the round is open, but they can bet on it through another account, which costs the
// bankroll; an owner who appoints an operator trusts them with that. A house that sees
// a winning bet arriving can still try to end the round first, by calling
// [EndRound], consigning the deed or passing it on, or to fill the round's risk limit from another account; the bet is
// then refused and the stake returned. Ending a round is final. Anyone can fill that
// limit with a few small bets on low targets.
//
// A refused bet has shown its seed to everyone. NEVER USE THAT SEED AGAIN: the house can
// pick its next secret to beat it.
//
// The house decides when to reveal and can settle in the same transaction, so it will
// usually collect the storage deposits its players paid. Count that deposit as a cost
// of playing.
//
// THE HOUSE MUST KEEP ITS SECRET UNTIL A BLOCK SHOWS THAT THE ROUND TAKES NO MORE BETS.
// Send it in a LATER transaction, never in the one that ends the round: a transaction is
// public before it is executed, and if it fails, the round is still open and everyone
// has the secret. Whoever reads it can beat the round.
//
// If a secret leaks, or you remove or replace an operator who opened the round, call
// [EndRound] at once, after the change of operator: it stops new bets for good, and
// bets placed before it still settle.
package dice

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	Denom = "ugnot"

	MinTarget = int64(2)
	MaxTarget = int64(95)

	MinStake = int64(1_000)
	MaxStake = int64(1_000_000_000_000)

	// A round accepts bets for MinRoundBlocks..MaxRoundBlocks, then the house
	// has RevealBlocks to reveal.
	MinRoundBlocks = int64(5)
	MaxRoundBlocks = int64(20_000)
	RevealBlocks   = int64(1_000)

	// One bet may risk 1/20 of the free bankroll, one round 1/4 of it.
	BetRiskDivisor   = int64(20)
	RoundRiskDivisor = int64(4)

	// Seeds shorter than this are refused: they are too easy to guess.
	MinSeedLen = 16
	MaxSeedLen = 64

	// Whatever the rules say, a win pays between 90% and 100% of fair odds.
	MinReturnBps = int64(9_000)

	bps = int64(10_000)

	// BuiltInRules names the rules used until a module is accepted.
	BuiltInRules = "built-in"
	builtInBps   = int64(9_800)

	RenderLimit = 20

	// KeepResults is how many settled bets [Results] remembers.
	KeepResults = int64(20)
	// MaxSettle bounds one SettleMany; MaxScan the bets it may look at.
	MaxSettle = int64(50)
	MaxScan   = 100
)

// table holds the payout for each target from MinTarget to MaxTarget.
type table []int64

type candidate struct {
	payouts table
	epoch   int64
}

type round struct {
	id         int64
	epoch      int64 // the deed's epoch when the round was opened
	seq        int64 // the deed's number of consignments then
	commitment string
	secret     string // "" until revealed
	closeAt    int64  // bets while height < closeAt
	revealBy   int64  // reveal while closeAt <= height < revealBy, or once void
	risk       int64
	bets       int64
	ended      bool // the owner stopped it early, see EndRound
}

// A bet is stored as one short string while it is open and removed when it is
// settled, because its player pays for every byte.
type bet struct {
	id     int64
	round  int64
	player address
	target int64
	stake  int64
	payout int64 // paid on a win; fixed when the bet is placed
	seed   string
}

var (
	path string  // this realm's own path, as registered in deeds
	self address // this realm's coin address

	// Trees, not slices: a slice is loaded and saved whole, so each bet would make
	// every later payout dearer until none could be paid.
	rounds = avl.NewTree() // id -> *round
	bets   = avl.NewTree() // id -> encoded bet, unsettled ones only
	recent = avl.NewTree() // settlement number mod KeepResults -> a settled bet, as JSON
	used   = avl.NewTree() // every commitment ever published

	payouts    table // nil means built-in
	rulesFrom  = BuiltInRules
	candidates = avl.NewTree() // module path -> *candidate

	numBets  int64 // ever placed
	settled  int64 // ever settled
	reserved int64 // the payouts of all unsettled bets
	staked   int64 // stakes of settled bets
	paid     int64 // payouts of settled bets
)

func init(cur realm) {
	path = cur.PkgPath()
	self = cur.Address()
	owner := unsafe.OriginCaller()
	if owner == "" {
		// Only under `gno test`: on chain a deployment always has a creator.
		// Nobody holds this address, so the game would have no owner at all.
		owner = chain.PackageAddress(path + "#unowned")
	}
	deeds.Register(cross(cur), owner)
}

// --- players ---

// Play places a bet on the open round. Attach the stake. minPayout protects the
// player against a change of rules: the bet is refused if a win would pay less.
// seed is the player's own randomness: 16 to 64 letters or digits, RANDOM and new
// for every bet, because a house that can guess it can beat it.
func Play(cur realm, roundID, target, minPayout int64, seed string) int64 {
	player, stake := coinio.Receive(0, cur, Denom)
	r := mustRound(roundID)
	if consigned() {
		panic("the game is for sale; no bets until it is sold or withdrawn")
	}
	if r.epoch != deeds.Epoch(path) {
		panic("this round was opened by a previous owner")
	}
	if r.void() {
		panic("this round was ended early; it takes no more bets")
	}
	if runtime.ChainHeight() >= r.closeAt {
		panic("the round is closed")
	}
	if stake < MinStake || stake > MaxStake {
		panic("stake must be " + itoa(MinStake) + ".." + itoa(MaxStake) + Denom)
	}
	if !isSeed(seed) {
		panic("seed must be 16 to 64 random letters or digits")
	}
	payout := Payout(target, stake)
	if payout < minPayout {
		panic("a win pays " + itoa(payout) + Denom + ", less than the minimum asked")
	}
	risk := payout - stake
	if risk < 0 {
		risk = 0
	}
	// The stake has already arrived; it is not part of the bankroll it bets against.
	free := NetTreasury() - stake
	if risk > free/BetRiskDivisor || r.risk+risk > free/RoundRiskDivisor {
		panic("the bankroll cannot cover this bet")
	}
	r.risk += risk
	r.bets++
	reserved += payout
	b := &bet{id: numBets, round: r.id, player: player, target: target, stake: stake, payout: payout, seed: seed}
	bets.Set(pad(b.id), b.encode())
	numBets++
	deeds.Report(cross(cur), reserved)
	chain.Emit("BetPlaced", "bet", itoa(b.id), "round", itoa(r.id), "player", player.String(),
		"target", itoa(target), "stake", itoa(stake), "payout", itoa(payout))
	return b.id
}

// Settle closes a bet and pays the player if it won. Anyone may call it once the
// round's secret is revealed, or once the house has missed its deadline.
func Settle(cur realm, betID int64) bool {
	b := mustBet(betID)
	r := mustRound(b.round)
	if !r.decided() {
		panic("the round is not revealed yet; the house has until height " + itoa(r.revealBy))
	}
	won := settle(0, cur, b, r)
	deeds.Report(cross(cur), reserved)
	return won
}

// SettleMany settles up to limit decided bets, oldest first, and pays the winners
// among them. Anyone may call it. It returns how many it settled. It looks at MaxScan
// unsettled bets after leaving out the first skip, in the order of [OpenBets]: skip
// past a long round that is not decided yet.
func SettleMany(cur realm, skip int, limit int64) int64 {
	if skip < 0 || limit < 1 || limit > MaxSettle {
		panic("skip must not be negative and limit must be 1.." + itoa(MaxSettle))
	}
	var due []*bet
	bets.IterateByOffset(skip, MaxScan, func(key string, v any) bool {
		if b := decode(key, v.(string)); mustRound(b.round).decided() {
			due = append(due, b)
		}
		return int64(len(due)) == limit
	})
	if len(due) == 0 {
		panic("nothing to settle here")
	}
	for _, b := range due {
		settle(0, cur, b, mustRound(b.round))
	}
	deeds.Report(cross(cur), reserved)
	return int64(len(due))
}

// settle closes one decided bet. It takes the realm after a marker, so that it is
// not itself an entry point.
func settle(_ int, rlm realm, b *bet, r *round) bool {
	if !rlm.IsCurrent() {
		panic("settle needs the current realm")
	}
	roll, won := int64(-1), true // a round the house missed
	if r.secret != "" {
		roll = rollOf(r.secret, b)
		won = roll < b.target
	}
	bets.Remove(pad(b.id))
	recent.Set(pad(settled%KeepResults), b.json(true, won, roll))
	settled++
	reserved -= b.payout
	staked += b.stake
	if won {
		paid += b.payout
		coinio.Payout(0, rlm, b.player, Denom, b.payout)
	}
	chain.Emit("BetSettled", "bet", itoa(b.id), "round", itoa(r.id), "player", b.player.String(),
		"roll", itoa(roll), "won", strconv.FormatBool(won))
	return won
}

// --- the house ---

// OpenRound starts a round that accepts bets for blocks. commitment is
// hex(sha256("cosmicbull/dice|" + secret)); compute it OFF CHAIN, with a secret
// never used before. One round accepts bets at a time.
func OpenRound(cur realm, commitment string, blocks int64) int64 {
	assertOperator(cur)
	if !isHex64(commitment) {
		panic("commitment must be 64 lowercase hex characters")
	}
	if used.Has(commitment) {
		panic("this commitment was used before")
	}
	if blocks < MinRoundBlocks || blocks > MaxRoundBlocks {
		panic("blocks must be " + itoa(MinRoundBlocks) + ".." + itoa(MaxRoundBlocks))
	}
	now := runtime.ChainHeight()
	if takingBets() {
		panic("a round is already open")
	}
	used.Set(commitment, true)
	r := &round{id: NumRounds(), epoch: deeds.Epoch(path), seq: consignments(), commitment: commitment, closeAt: now + blocks, revealBy: now + blocks + RevealBlocks}
	rounds.Set(pad(r.id), r)
	chain.Emit("RoundOpened", "round", itoa(r.id), "commitment", commitment, "closeAt", itoa(r.closeAt), "revealBy", itoa(r.revealBy))
	return r.id
}

// EndRound stops the open round for good, before its time. No bet is taken any more,
// the bankroll and the rules are free again, and bets already placed keep their terms.
// ONCE A BLOCK SHOWS THE ROUND AS void, reveal the secret in another transaction and
// they settle; otherwise the deadline passes and they win.
// Owner only, and not the operator: an owner uses it when a secret has leaked or after
// removing or replacing an operator, who still knows the secret of a round they opened.
func EndRound(cur realm) {
	if deeds.Owner(path) != cur.Previous().Address() {
		panic("only the deed's owner may end a round")
	}
	if !takingBets() {
		panic("no round is taking bets")
	}
	r := mustRound(NumRounds() - 1)
	r.ended = true
	chain.Emit("RoundEnded", "round", itoa(r.id))
}

// Reveal publishes the secret of a round that takes no more bets: it closed, or it
// ended early. Anyone who has the secret may call this, so a round opened before a sale
// can still be revealed after it.
func Reveal(cur realm, roundID int64, secret string) {
	r := mustRound(roundID)
	if r.secret != "" {
		panic("already revealed")
	}
	now := runtime.ChainHeight()
	if now < r.closeAt && !r.void() {
		panic("the round is still open")
	}
	if now >= r.revealBy {
		panic("too late; the round's bets are paid as wins")
	}
	if !isHex64(secret) || commit(secret) != r.commitment {
		panic("the secret does not match the commitment")
	}
	r.secret = secret
	chain.Emit("RoundRevealed", "round", itoa(r.id), "secret", secret)
}

// Fund adds the attached coins to the bankroll. It is not a deposit: only the
// owner can take coins out.
func Fund(cur realm) {
	from, amount := coinio.Receive(0, cur, Denom)
	chain.Emit("Funded", "from", from.String(), "amount", itoa(amount))
}

// Withdraw pays amount of the unreserved bankroll to the owner. The owner or the
// operator may call it; the coins always go to the owner. It is refused while a
// round takes bets, so the house cannot turn away a bet it knows will win by
// emptying the bankroll first.
func Withdraw(cur realm, amount int64) {
	assertOperator(cur)
	assertTermsOpen()
	if amount <= 0 || amount > NetTreasury() {
		panic("amount must be 1.." + itoa(NetTreasury()) + Denom)
	}
	owner := deeds.Owner(path)
	coinio.Payout(0, cur, owner, Denom, amount)
	chain.Emit("Withdrawn", "to", owner.String(), "amount", itoa(amount))
}

// --- replaceable rules ---

// ProposeRules offers a table of payouts: for each target from MinTarget to MaxTarget,
// what a win pays in basis points of the stake, stake included, separated by commas, as
// [LivePayouts] prints it. A realm calls it, usually from init, and may live in any
// namespace. The table is plain data: no code of that realm ever runs here. Prices
// outside 90% to 100% of fair odds are moved to the nearest limit. A proposal cannot be
// replaced while the same owner holds the deed. Inspect one with [ProposedPayouts].
func ProposeRules(cur realm, prices string) {
	from := cur.Previous()
	if !from.IsCode() || from.IsEphemeral() || from.Subpath() != "" {
		panic("only a deployed realm may propose rules")
	}
	epoch := deeds.Epoch(path)
	if v := candidates.Get(from.PkgPath()); v != nil && v.(*candidate).epoch == epoch {
		panic("already proposed by this realm")
	}
	fields := strings.Split(prices, ",")
	if n := int(MaxTarget - MinTarget + 1); len(fields) != n {
		panic("prices must be " + strconv.Itoa(n) + " numbers separated by commas")
	}
	t := make(table, len(fields))
	for i, f := range fields {
		t[i] = clamp(MinTarget+int64(i), num(f))
	}
	candidates.Set(from.PkgPath(), &candidate{payouts: t, epoch: epoch})
	chain.Emit("RulesProposed", "from", from.PkgPath())
}

// AcceptRules switches to the module proposed by the realm at from. reviewed is the
// SHA-256, in lowercase hex, of the [ProposedPayouts] you looked at: anything else
// is refused. Bets already placed keep the payout they were placed under. Not while
// a round takes bets.
func AcceptRules(cur realm, from, reviewed string) {
	assertOperator(cur)
	assertTermsOpen()
	c := mustCandidate(from)
	if sum := sha256.Sum256([]byte(c.payouts.String())); hex.EncodeToString(sum[:]) != reviewed {
		panic("these are not the payouts you reviewed")
	}
	payouts, rulesFrom = c.payouts, from
	chain.Emit("RulesAccepted", "from", from)
}

// RevertRules returns to the built-in rules. Not while a round takes bets.
func RevertRules(cur realm) {
	assertOperator(cur)
	assertTermsOpen()
	payouts, rulesFrom = nil, BuiltInRules
	chain.Emit("RulesReverted")
}

// --- views ---

// Payout returns what a win on target pays for stake, under the live rules.
func Payout(target, stake int64) int64 {
	if target < MinTarget || target > MaxTarget {
		panic("target must be " + itoa(MinTarget) + ".." + itoa(MaxTarget))
	}
	p := 100 * bps / target * builtInBps / bps
	if payouts != nil {
		p = payouts[target-MinTarget]
	}
	return stake * p / bps
}

// ProposedPayouts returns what the module at from would pay, in basis points of
// the stake, for each target from MinTarget to MaxTarget, separated by commas. It
// is exactly what [AcceptRules] would put in force.
func ProposedPayouts(from string) string { return mustCandidate(from).payouts.String() }

// LivePayouts returns the payouts in force, in the same form.
func LivePayouts() string {
	t := payouts
	if t == nil {
		for target := MinTarget; target <= MaxTarget; target++ {
			t = append(t, Payout(target, bps))
		}
	}
	return t.String()
}

func Path() string       { return path }
func Address() address   { return self }
func Held() int64        { return coinio.HeldAt(self, Denom) }
func Reserved() int64    { return reserved }
func Liabilities() int64 { return reserved }
func NetTreasury() int64 { return Held() - reserved }
func LiveRules() string  { return rulesFrom }
func NumRounds() int64   { return int64(rounds.Size()) }
func NumBets() int64     { return numBets }
func Unsettled() int64   { return int64(bets.Size()) }
func Staked() int64      { return staked }
func Paid() int64        { return paid }

// JSON returns the game's state as a JSON object, for clients.
func JSON() string {
	return `{"path":` + strconv.Quote(path) + `,"address":"` + self.String() +
		`","held":` + itoa(Held()) + `,"reserved":` + itoa(reserved) +
		`,"staked":` + itoa(staked) + `,"paid":` + itoa(paid) +
		`,"rounds":` + itoa(NumRounds()) + `,"bets":` + itoa(numBets) + `,"unsettled":` + itoa(Unsettled()) +
		`,"rules":` + strconv.Quote(rulesFrom) + `,"consigned":` + strconv.FormatBool(consigned()) +
		`,"epoch":` + itoa(deeds.Epoch(path)) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// RoundJSON returns one round as a JSON object.
func RoundJSON(id int64) string {
	r := mustRound(id)
	return `{"id":` + itoa(r.id) + `,"epoch":` + itoa(r.epoch) + `,"commitment":"` + r.commitment +
		`","secret":"` + r.secret + `","closeAt":` + itoa(r.closeAt) + `,"revealBy":` + itoa(r.revealBy) +
		`,"bets":` + itoa(r.bets) + `,"risk":` + itoa(r.risk) + `,"state":"` + r.state() + `"}`
}

// BetJSON returns one unsettled bet as a JSON object.
func BetJSON(id int64) string { return mustBet(id).json(false, false, -1) }

// OpenBets returns unsettled bets as a JSON list, oldest first: at most limit of
// them, up to 100, after skipping offset.
func OpenBets(offset, limit int) string {
	if offset < 0 || limit < 1 || limit > 100 {
		panic("offset must not be negative and limit must be 1..100")
	}
	var out []string
	bets.IterateByOffset(offset, limit, func(key string, v any) bool {
		out = append(out, decode(key, v.(string)).json(false, false, -1))
		return false
	})
	return "[" + strings.Join(out, ",") + "]"
}

// Results returns the last [KeepResults] settled bets as a JSON list, newest first.
// Older ones are in the chain's BetSettled events.
func Results() string {
	var out []string
	for i := settled - 1; i >= 0 && i >= settled-KeepResults; i-- {
		out = append(out, recent.Get(pad(i%KeepResults)).(string))
	}
	return "[" + strings.Join(out, ",") + "]"
}

// --- internals ---

// decided reports whether every bet of the round can be settled.
func (r *round) decided() bool { return r.secret != "" || runtime.ChainHeight() >= r.revealBy }

// void reports whether a round ended early: its owner ended it, or the deed changed
// hands or was consigned after it opened. Nothing opens it again.
func (r *round) void() bool {
	return r.ended || r.epoch != deeds.Epoch(path) || r.seq != consignments()
}

func consignments() int64 {
	_, _, seq, _ := deeds.Consignment(path)
	return seq
}

// takingBets reports whether the last round is still open.
func takingBets() bool {
	n := NumRounds()
	if n == 0 {
		return false
	}
	last := mustRound(n - 1)
	return !last.void() && runtime.ChainHeight() < last.closeAt
}

// assertTermsOpen keeps what a player was offered from changing under them.
func assertTermsOpen() {
	if takingBets() {
		panic("not while a round is taking bets")
	}
}

func (b *bet) encode() string {
	return strings.Join([]string{itoa(b.round), b.player.String(), itoa(b.target), itoa(b.stake), itoa(b.payout), b.seed}, "|")
}

// decode reads what encode wrote. No field can contain the separator.
func decode(key, s string) *bet {
	f := strings.Split(s, "|")
	return &bet{id: num(key), round: num(f[0]), player: address(f[1]), target: num(f[2]), stake: num(f[3]), payout: num(f[4]), seed: f[5]}
}

func (b *bet) json(settled, won bool, roll int64) string {
	return `{"id":` + itoa(b.id) + `,"round":` + itoa(b.round) + `,"player":"` + b.player.String() +
		`","target":` + itoa(b.target) + `,"stake":` + itoa(b.stake) + `,"payout":` + itoa(b.payout) +
		`,"seed":"` + b.seed + `","settled":` + strconv.FormatBool(settled) +
		`,"won":` + strconv.FormatBool(won) + `,"roll":` + itoa(roll) + `}`
}

func (r *round) state() string {
	now := runtime.ChainHeight()
	switch {
	case r.secret != "":
		return "revealed"
	case now >= r.revealBy:
		return "forfeited"
	case now >= r.closeAt:
		return "closed"
	case r.void():
		return "void"
	default:
		return "open"
	}
}

func rollOf(secret string, b *bet) int64 {
	sum := sha256.Sum256([]byte(secret + "|" + b.seed + "|" + b.player.String()))
	return int64(binary.BigEndian.Uint64(sum[:8]) % 100)
}

func commit(secret string) string {
	sum := sha256.Sum256([]byte("cosmicbull/dice|" + secret))
	return hex.EncodeToString(sum[:])
}

func consigned() bool {
	_, _, _, live := deeds.Consignment(path)
	return live
}

func assertOperator(cur realm) {
	if !deeds.CanOperate(path, cur.Previous().Address()) {
		panic("only the deed's owner or operator, and not while the game is consigned")
	}
}

func mustRound(id int64) *round {
	if id < 0 || id >= NumRounds() {
		panic("unknown round")
	}
	return rounds.Get(pad(id)).(*round)
}

func mustBet(id int64) *bet {
	if id < 0 || id >= numBets {
		panic("unknown bet")
	}
	v := bets.Get(pad(id))
	if v == nil {
		panic("already settled")
	}
	return decode(pad(id), v.(string))
}

func mustCandidate(from string) *candidate {
	v := candidates.Get(from)
	if v == nil {
		panic("no proposal from " + from)
	}
	c := v.(*candidate)
	if c.epoch != deeds.Epoch(path) {
		panic("proposed under a previous owner; propose again")
	}
	return c
}

// clamp keeps a payout between 90% and 100% of fair odds for the target.
func clamp(target, p int64) int64 {
	fair := 100 * bps / target
	if p > fair {
		return fair
	}
	if floor := fair * MinReturnBps / bps; p < floor {
		return floor
	}
	return p
}

func (t table) String() string {
	out := make([]string, len(t))
	for i, p := range t {
		out[i] = itoa(p)
	}
	return strings.Join(out, ",")
}

// pad makes ids sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func isSeed(s string) bool {
	if len(s) < MinSeedLen || len(s) > MaxSeedLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return false
		}
	}
	return true
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func num(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}

// Render shows the game's state. It takes no input from the path.
func Render(_ string) string {
	out := "# dice\n\n**Test tokens only.** A dice game that can be sold whole: control, bankroll and rules.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	if consigned() {
		out += "- **for sale: bets and withdrawals are locked**\n"
	}
	out += "- bankroll held: " + itoa(Held()) + Denom + "\n- reserved for " + itoa(Unsettled()) + " unsettled bets: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom + "\n- settled: " + itoa(staked) + Denom + " staked, " + itoa(paid) + Denom + " paid\n- rules: " + rulesFrom + "\n\n"
	out += "| round | state | bets | closes at | reveal by |\n|---|---|---|---|---|\n"
	for i, n := NumRounds()-1, 0; i >= 0 && n < RenderLimit; i, n = i-1, n+1 {
		r := mustRound(i)
		out += "| " + itoa(r.id) + " | " + r.state() + " | " + itoa(r.bets) + " | " + itoa(r.closeAt) + " | " + itoa(r.revealBy) + " |\n"
	}
	return out
}
