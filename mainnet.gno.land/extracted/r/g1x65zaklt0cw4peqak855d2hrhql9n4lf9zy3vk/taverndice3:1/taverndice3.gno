// Tavern Dice Duel v3 — provably fair dice duels with real ugnot escrow.
//
// v3 (7 Dec 2026, Beny-approved scope) adds exactly one thing over the
// live v2 realm, which stays untouched as history: read-only result
// getters (DuelResult, BetResult) so a client can show the actual dice
// after settlement instead of only naming a winner. Each getter
// answers in a fixed token layout with an explicit result sub-status
// (settled, tie, timeout, cancelled, pending, ...) derived realm-side
// from stored state, and never exposes a secret before its game is
// resolved (see the invariant on DuelResult). No game rule changes:
// the commitment domain "taverndice/commit/v2" and the roll domains
// are unchanged, so existing clients' CommitOf computations stay
// valid.
//
// v2 added over v1: a 90-block accept window with anyone-callable
// expiry refunds (RefundExpiredDuel), and stored-commitment getters
// (DuelCommitment, BetCommitment, HouseCommitment) for pre-reveal
// secret verification.
//
// Headline mode: PvP commit-reveal duel. Second mode: house table on
// the same commit-reveal core.
//
// Fairness: dice derive from BOTH sides' committed secrets; chain height
// is used only for deadlines, never as randomness. Escrow is real testnet
// ugnot held at the realm address: stakes arrive with the opening/accepting
// calls, payouts are made by the realm banker on settlement, timeout, or
// refund. The PvP mode has no admin keys and no pause. The house mode adds
// exactly one privileged role — the realm owner (deployer), who funds the
// house bankroll and posts the house commitment; the owner cannot touch
// PvP pots, cannot withdraw bankroll that backs open bets, and cannot
// abort a losing house round (non-reveal pays every revealed bet in full).
// The 1% PvP tavern fee stays in the realm balance as a visible fee jar
// (accounted in FeeJar()); there is no fee withdrawal by design.
package taverndice3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

type Status int

const (
	StatusOpen    Status = iota // challenger committed + staked, waiting for opponent
	StatusMatched               // both committed + staked, reveal window running
	StatusSettled               // pot paid or stakes refunded
)

type Duel struct {
	ID         int
	Challenger address
	Opponent   address
	Stake      int64 // ugnot, matched by both sides
	CommitC    string
	CommitO    string
	SecretC    string
	SecretO    string
	RevealedC  bool  // challenger revealed a secret matching CommitC
	RevealedO  bool  // opponent revealed a secret matching CommitO
	AcceptDeadline int64 // chain height by which an opponent must accept (v2)
	Deadline   int64 // chain height by which both must reveal (set on accept)
	Status     Status
	Winner     address
}

var (
	duels  = map[int]*Duel{}
	nextID = 1
	feeJar int64 // accumulated 1% tavern fees, in ugnot, held at the realm address
)

const revealWindow = 100 // blocks

const acceptWindow = 90 // blocks an open duel waits for an opponent (v2)

// requireStakePayment verifies that this call actually escrowed `stake`
// ugnot at the realm address. The IsUserCall guard and the OriginSend
// amount check are a pair and must stay together: OriginSend() reports the
// coins attached to the original transaction, which only guarantees receipt
// by this realm when the caller is a pure EOA (maketx call). An intermediate
// realm or a maketx-run script could consume the envelope first and leave
// OriginSend() describing a phantom payment.
func requireStakePayment(cur realm, stake int64) {
	if !cur.Previous().IsUserCall() {
		panic("stake must be paid directly by an EOA (maketx call)")
	}
	sent := unsafe.OriginSend()
	if int64(sent.AmountOf("ugnot")) != stake || len(sent) != 1 {
		panic("wrong stake amount: send exactly the duel stake in ugnot")
	}
}

// ---- Hash encoding (v2) ----
//
// All hash inputs are built from a domain tag plus length-prefixed
// fields, so no two distinct input tuples can produce the same byte
// string (the v1 "|" concatenation let ("a|b","c") collide with
// ("a","b|c")). SHA-256 assumptions, stated plainly: commitment
// binding rests on collision resistance; hiding rests on preimage
// resistance together with secret entropy (clients generate 32-byte
// random secrets — a weak secret can be brute-forced); dice
// derivation treats SHA-256 as a random-oracle-style heuristic,
// which is standard practice but not a formal proof.

// encField appends a uint32 big-endian length prefix plus the field
// bytes. Length-prefixing makes concatenated fields injective.
func encField(b []byte, s string) []byte {
	n := uint32(len(s))
	b = append(b, byte(n>>24), byte(n>>16), byte(n>>8), byte(n))
	return append(b, s...)
}

// encU32 appends a uint32 in big-endian form.
func encU32(b []byte, v uint32) []byte {
	return append(b, byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

// encU64 appends a uint64 in big-endian form.
func encU64(b []byte, v uint64) []byte {
	return append(b,
		byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32),
		byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

// commit returns the hex-encoded domain-separated sha256 of a secret.
// Hex keeps commitments passable as plain string arguments through
// gnokey, Adena, and gnoweb without binary-encoding surprises.
func commit(secret string) string {
	h := sha256.Sum256(encField([]byte("taverndice/commit/v2"), secret))
	return hex.EncodeToString(h[:])
}

// diceStream draws two unbiased dice (1..6 each) from a
// counter-extended SHA-256 stream over a domain-separated prefix:
// block i = sha256(prefix || uint32be(i)). Each block yields eight
// 4-byte big-endian chunks; a chunk is accepted only below 4294967292
// (the largest multiple of 6 in 2^32), which removes modulo bias
// exactly. At most 128 chunks (16 blocks) are examined; exhausting
// them panics deterministically instead of returning a biased die.
// Exhaustion probability is (4/2^32)^128 = 2^-3840, and a panic
// degrades settlement to the timeout path, never to a biased roll.
func diceStream(prefix []byte) (int, int) {
	const maxChunks = 128
	const acceptBelow = uint32(4294967292)
	var dice [2]int
	found := 0
	chunks := 0
	for counter := uint32(0); found < 2; counter++ {
		block := sha256.Sum256(encU32(prefix, counter))
		for i := 0; i < 8 && found < 2; i++ {
			chunks++
			if chunks > maxChunks {
				panic("entropy stream exhausted")
			}
			v := uint32(block[4*i])<<24 | uint32(block[4*i+1])<<16 |
				uint32(block[4*i+2])<<8 | uint32(block[4*i+3])
			if v >= acceptBelow {
				continue
			}
			dice[found] = int(v%6) + 1
			found++
		}
	}
	return dice[0], dice[1]
}

// CommitOf exposes the commitment function so clients/tests can match it.
func CommitOf(secret string) string { return commit(secret) }

// DuelCommitment returns the commitment stored on-chain for one side of
// a duel (side 0 = challenger, 1 = opponent; "" when that side has not
// committed yet, e.g. the opponent of an open duel). A client compares
// CommitOf(its secret) against this value before broadcasting a reveal,
// so a mismatched secret is caught locally instead of bricking the
// reveal on-chain. Commitments are public by design — they are hashes,
// and revealing one discloses nothing about the secret.
func DuelCommitment(id int, side int) string {
	d := mustDuel(id)
	switch side {
	case 0:
		return d.CommitC
	case 1:
		return d.CommitO
	default:
		panic("unknown side")
	}
}

// requireCommitment rejects the commitment of the empty secret. Reveal
// state is tracked by explicit flags, never by comparing stored secrets
// to "", but an empty-secret commitment is refused at the door as a
// second line of defense: no stored commitment may ever correspond to
// the empty secret.
func requireCommitment(commitment string) {
	if commitment == commit("") {
		panic("empty-secret commitment not allowed")
	}
}

// OpenDuel escrows the challenger's stake (sent with the call) and records
// their secret commitment. The duel stays open for acceptWindow blocks;
// after that it can no longer be accepted and anyone may refund the
// stake via RefundExpiredDuel. Returns the duel id.
func OpenDuel(cur realm, stake int64, commitment string) int {
	if stake <= 0 {
		panic("stake must be positive")
	}
	requireCommitment(commitment)
	requireStakePayment(cur, stake)
	me := cur.Previous().Address()
	id := nextID
	nextID++
	duels[id] = &Duel{
		ID: id, Challenger: me, Stake: stake, CommitC: commitment,
		AcceptDeadline: runtime.ChainHeight() + acceptWindow, Status: StatusOpen,
	}
	return id
}

// AcceptDuel escrows the opponent's matching stake and starts the reveal
// window. The accept must land within the accept window; an expired
// open duel can only be refunded.
func AcceptDuel(cur realm, id int, commitment string) {
	d := mustDuel(id)
	if d.Status != StatusOpen {
		panic("duel not open")
	}
	if runtime.ChainHeight() > d.AcceptDeadline {
		panic("accept window closed")
	}
	me := cur.Previous().Address()
	if me == d.Challenger {
		panic("cannot duel yourself")
	}
	requireCommitment(commitment)
	requireStakePayment(cur, d.Stake)
	d.Opponent = me
	d.CommitO = commitment
	d.Deadline = runtime.ChainHeight() + revealWindow
	d.Status = StatusMatched
}

// CancelOpenDuel lets the challenger withdraw an unmatched duel and reclaim
// the escrowed stake.
func CancelOpenDuel(cur realm, id int) {
	d := mustDuel(id)
	if d.Status != StatusOpen {
		panic("duel not open")
	}
	if cur.Previous().Address() != d.Challenger {
		panic("only the challenger can cancel an open duel")
	}
	d.Status = StatusSettled
	sendUgnot(cur, d.Challenger, d.Stake)
}

// RefundExpiredDuel refunds the challenger's stake when an open duel's
// accept window has closed with no opponent. Anyone may call it — the
// refund always goes to the challenger — so an unmatched stake is
// never stranded waiting for the challenger to cancel. A matched duel
// is not refundable here: once accepted, only the reveal/timeout rules
// resolve it.
func RefundExpiredDuel(cur realm, id int) {
	d := mustDuel(id)
	if d.Status != StatusOpen {
		panic("duel not open")
	}
	if runtime.ChainHeight() <= d.AcceptDeadline {
		panic("accept window still open")
	}
	d.Status = StatusSettled
	sendUgnot(cur, d.Challenger, d.Stake)
}

// Reveal records a duelist's secret after checking it against their
// commitment. The second reveal settles the duel. Knowing the secret is
// the credential; settlement always pays the duelist addresses, so who
// relays a reveal cannot redirect the pot.
func Reveal(cur realm, id int, secret string) {
	me := cur.Previous().Address()
	d := mustDuel(id)
	if d.Status != StatusMatched {
		panic("duel not in reveal phase")
	}
	if runtime.ChainHeight() > d.Deadline {
		panic("reveal window closed")
	}
	switch me {
	case d.Challenger:
		if commit(secret) != d.CommitC {
			panic("secret does not match commitment")
		}
		d.SecretC = secret
		d.RevealedC = true
	case d.Opponent:
		if commit(secret) != d.CommitO {
			panic("secret does not match commitment")
		}
		d.SecretO = secret
		d.RevealedO = true
	default:
		panic("not a duelist")
	}
	if d.RevealedC && d.RevealedO {
		settle(cur, d)
	}
}

// ClaimTimeout resolves a matched duel after the reveal deadline: the
// revealer wins the pot; if neither revealed, both stakes refund. Anyone
// may call it — payouts go to the duelist addresses regardless.
func ClaimTimeout(cur realm, id int) {
	d := mustDuel(id)
	if d.Status != StatusMatched {
		panic("duel not in reveal phase")
	}
	if runtime.ChainHeight() <= d.Deadline {
		panic("reveal window still open")
	}
	switch {
	case d.RevealedC && !d.RevealedO:
		payPot(cur, d, d.Challenger)
	case d.RevealedO && !d.RevealedC:
		payPot(cur, d, d.Opponent)
	default:
		d.Status = StatusSettled
		sendUgnot(cur, d.Challenger, d.Stake)
		sendUgnot(cur, d.Opponent, d.Stake)
	}
}

func settle(cur realm, d *Duel) {
	c := roll(d.SecretC, d.SecretO, "c")
	o := roll(d.SecretC, d.SecretO, "o")
	switch {
	case c > o:
		payPot(cur, d, d.Challenger)
	case o > c:
		payPot(cur, d, d.Opponent)
	default:
		d.Status = StatusSettled
		sendUgnot(cur, d.Challenger, d.Stake)
		sendUgnot(cur, d.Opponent, d.Stake)
	}
}

// roll returns a two-dice sum (2..12) derived from both secrets and the
// player tag, so neither secret alone determines either roll.
func roll(secretC, secretO, who string) int {
	d1, d2 := rollDice(secretC, secretO, who)
	return d1 + d2
}

// rollDice returns the two individual dice behind roll(), derived from
// the same domain-separated stream. Settlement uses roll(); the v3
// result getters use rollDice() so clients can display both dice, not
// just the sum. The derivation is identical either way.
func rollDice(secretC, secretO, who string) (int, int) {
	prefix := []byte("taverndice/roll/v2")
	prefix = encField(prefix, secretC)
	prefix = encField(prefix, secretO)
	prefix = encField(prefix, who)
	return diceStream(prefix)
}

func payPot(cur realm, d *Duel, winner address) {
	pot := 2 * d.Stake
	fee := pot / 100 // 1% tavern fee, retained in the realm balance
	feeJar += fee
	d.Winner = winner
	d.Status = StatusSettled
	sendUgnot(cur, winner, pot-fee)
}

func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

func mustDuel(id int) *Duel {
	d, ok := duels[id]
	if !ok {
		panic("no such duel")
	}
	return d
}

// FeeJar returns the accumulated tavern fees in ugnot.
func FeeJar() int64 { return feeJar }

// ---- House table (second mode, same commit-reveal core) ----
//
// The house is a standing counterparty. For each round the owner
// pre-commits sha256(secret_h) before any bet exists; players then bet
// against that commitment with their own secret commitments. The roll
// derives from both secrets plus the round/bet ids, so neither side can
// bias it: the house committed before seeing player secrets, and players
// cannot compute the roll without the house secret. Aborting is useless
// for both sides — a house that never reveals pays every revealed bet
// its full win payout, and a player who withholds a reveal after the
// house reveal forfeits the stake, which is never better than revealing.
//
// Payouts are total returns (stake included): Low/High pay 2.3x, Seven
// pays 5.7x. With two-dice probabilities 15/36, 6/36, 15/36 that is a
// uniform, transparent house edge of about 4.2%, shown in Render().
// Every open bet reserves its win profit against the bankroll, and a
// single bet's profit liability is capped at a quarter of the
// unreserved bankroll, so the table can always pay.

type BetType int

const (
	BetLow   BetType = iota // two-dice sum 2..6
	BetSeven                // two-dice sum 7
	BetHigh                 // two-dice sum 8..12
)

const (
	houseBetWindow    = 50  // blocks a round accepts bets
	houseRevealWindow = 100 // blocks after betting closes for reveals
	minHouseStake     = 100 // ugnot
)

type HouseRound struct {
	ID             int
	HouseCommit    string
	HouseSecret    string
	HouseRevealed  bool  // house revealed a secret matching HouseCommit
	BetDeadline    int64 // chain height by which bets must be placed
	RevealDeadline int64 // chain height by which both sides must reveal
	Finalized      bool
	Defaulted      bool // house never revealed; auto-win path taken
}

type Wager struct {
	ID             int
	RoundID        int
	Player         address
	BetType        BetType
	Stake          int64 // ugnot, escrowed at the realm address
	Commit         string
	Secret         string
	PlayerRevealed bool // bettor revealed a secret matching Commit
	Roll           int  // two-dice sum, 0 until settled by roll
	Resolved       bool
	Won            bool
	Payout         int64 // total paid to the player (0 on loss/forfeit, stake on refund)
}

var (
	owner    address // deployer; set once in init
	bankroll int64   // house equity in ugnot, held at the realm address
	reserved int64   // sum of win-profit liabilities of unresolved bets

	rounds        = map[int]*HouseRound{}
	bets          = map[int]*Wager{}
	nextRoundID   = 1
	nextBetID     = 1
	activeRoundID = 0 // 0 = no round accepting bets or awaiting settlement

	houseRoundsPlayed int
	houseBetsPlaced   int
	houseBetsWon      int
	housePaidOut      int64 // total paid to winning players, ugnot
)

func init(cur realm) {
	owner = cur.Previous().Address()
}

// Owner returns the realm owner (deployer): the only address that may
// fund or withdraw the house bankroll and post house commitments.
func Owner() address { return owner }

// InitOwner claims ownership when init ran without a previous realm
// (test harnesses, genesis contexts). On a normal deploy init already
// sets the owner to the deployer, so this can never reassign it; the
// deploy checklist still verifies Owner() right after deployment.
func InitOwner(cur realm) {
	if len(owner) != 0 {
		panic("owner already defined")
	}
	owner = cur.Previous().Address()
}

func requireOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the realm owner can do that")
	}
}

// houseProfit returns the profit part of a winning payout (the amount
// the bankroll must cover beyond returning the stake).
func houseProfit(betType BetType, stake int64) int64 {
	if betType == BetSeven {
		return stake * 47 / 10 // 5.7x total return
	}
	return stake * 13 / 10 // 2.3x total return
}

// PayoutFor returns the total return (stake + profit) for a winning bet.
func PayoutFor(betType int, stake int64) int64 {
	return stake + houseProfit(BetType(betType), stake)
}

func betWins(betType BetType, roll int) bool {
	switch betType {
	case BetLow:
		return roll <= 6
	case BetSeven:
		return roll == 7
	default: // BetHigh
		return roll >= 8
	}
}

// houseRoll returns the two-dice sum for a bet, derived from both
// secrets and the round/bet ids so a reused secret pair still rolls
// independently per bet.
func houseRoll(secretH, secretP string, roundID, betID int) int {
	d1, d2 := houseRollDice(secretH, secretP, roundID, betID)
	return d1 + d2
}

// houseRollDice returns the two individual dice behind houseRoll(),
// from the same domain-separated stream. Settlement uses houseRoll();
// the v3 result getters use houseRollDice() so clients can display
// both dice, not just the sum. The derivation is identical either way.
func houseRollDice(secretH, secretP string, roundID, betID int) (int, int) {
	prefix := []byte("taverndice/hroll/v2")
	prefix = encField(prefix, secretH)
	prefix = encField(prefix, secretP)
	prefix = encU64(prefix, uint64(roundID))
	prefix = encU64(prefix, uint64(betID))
	return diceStream(prefix)
}

// FundBankroll adds the ugnot sent with the call to the house bankroll.
// Owner only; the amount is read from the transaction envelope under
// the same IsUserCall guard as stake payments.
func FundBankroll(cur realm) int64 {
	requireOwner(cur)
	if !cur.Previous().IsUserCall() {
		panic("funding must be paid directly by an EOA (maketx call)")
	}
	sent := unsafe.OriginSend()
	amount := int64(sent.AmountOf("ugnot"))
	if amount <= 0 || len(sent) != 1 {
		panic("send a positive amount of ugnot")
	}
	bankroll += amount
	return bankroll
}

// WithdrawBankroll returns unreserved bankroll to the owner. Funds
// backing open bets (reserved) can never be withdrawn.
func WithdrawBankroll(cur realm, amount int64) {
	requireOwner(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if amount > bankroll-reserved {
		panic("withdrawal would underfund open bets")
	}
	bankroll -= amount
	sendUgnot(cur, owner, amount)
}

// HouseCommit opens a house round with the house's secret commitment.
// One round is active at a time; the next round opens only after the
// previous one is finalized.
func HouseCommit(cur realm, commitment string) int {
	requireOwner(cur)
	if activeRoundID != 0 {
		panic("a house round is already active")
	}
	if commitment == "" {
		panic("empty house commitment")
	}
	requireCommitment(commitment)
	h := runtime.ChainHeight()
	id := nextRoundID
	nextRoundID++
	rounds[id] = &HouseRound{
		ID:             id,
		HouseCommit:    commitment,
		BetDeadline:    h + houseBetWindow,
		RevealDeadline: h + houseBetWindow + houseRevealWindow,
	}
	activeRoundID = id
	return id
}

// HouseBet escrows the player's stake (sent with the call) and records
// their secret commitment against the round's standing house
// commitment. The bet's win profit is reserved against the bankroll
// and capped at a quarter of the unreserved bankroll.
func HouseBet(cur realm, roundID int, betType int, stake int64, commitment string) int {
	r := mustRound(roundID)
	if r.Finalized || r.HouseRevealed || runtime.ChainHeight() > r.BetDeadline {
		panic("betting is closed for this round")
	}
	if betType < 0 || betType > 2 {
		panic("unknown bet type")
	}
	if stake < minHouseStake {
		panic("stake below house minimum")
	}
	me := cur.Previous().Address()
	if me == owner {
		panic("the house cannot bet against itself")
	}
	requireCommitment(commitment)
	if !cur.Previous().IsUserCall() {
		panic("stake must be paid directly by an EOA (maketx call)")
	}
	sent := unsafe.OriginSend()
	if int64(sent.AmountOf("ugnot")) != stake || len(sent) != 1 {
		panic("wrong stake amount: send exactly the bet stake in ugnot")
	}
	liability := houseProfit(BetType(betType), stake)
	if liability*4 > bankroll-reserved {
		panic("bet exceeds the bankroll cap")
	}
	reserved += liability
	id := nextBetID
	nextBetID++
	bets[id] = &Wager{
		ID: id, RoundID: roundID, Player: me,
		BetType: BetType(betType), Stake: stake, Commit: commitment,
	}
	houseBetsPlaced++
	return id
}

// PlayerReveal records the bettor's secret after checking it against
// their commitment. If the house has already revealed, the bet settles
// immediately.
func PlayerReveal(cur realm, betID int, secret string) {
	b := mustBet(betID)
	if b.Resolved {
		panic("bet already resolved")
	}
	if b.PlayerRevealed {
		panic("secret already revealed")
	}
	if cur.Previous().Address() != b.Player {
		panic("only the bettor can reveal")
	}
	r := mustRound(b.RoundID)
	if runtime.ChainHeight() > r.RevealDeadline {
		panic("reveal window closed")
	}
	if commit(secret) != b.Commit {
		panic("secret does not match commitment")
	}
	b.Secret = secret
	b.PlayerRevealed = true
	if r.HouseRevealed {
		settleBet(cur, r, b)
		maybeFinalizeRound(r)
	}
}

// HouseReveal reveals the house secret for a round (betting must be
// closed first, so no bettor can bet with knowledge of the secret) and
// settles every revealed bet.
func HouseReveal(cur realm, roundID int, secret string) {
	requireOwner(cur)
	r := mustRound(roundID)
	if r.Finalized {
		panic("round already finalized")
	}
	if r.HouseRevealed {
		panic("house secret already revealed")
	}
	if runtime.ChainHeight() <= r.BetDeadline {
		panic("betting still open")
	}
	if runtime.ChainHeight() > r.RevealDeadline {
		panic("reveal window closed")
	}
	if commit(secret) != r.HouseCommit {
		panic("secret does not match commitment")
	}
	r.HouseSecret = secret
	r.HouseRevealed = true
	for _, b := range bets {
		if b.RoundID == roundID && !b.Resolved && b.PlayerRevealed {
			settleBet(cur, r, b)
		}
	}
	maybeFinalizeRound(r)
}

// SettleHouseRound finalizes a round after the house reveal and the
// reveal deadline: bets whose players never revealed forfeit their
// stake to the bankroll. Anyone may call it.
func SettleHouseRound(cur realm, roundID int) {
	r := mustRound(roundID)
	if r.Finalized {
		panic("round already finalized")
	}
	if !r.HouseRevealed {
		panic("house has not revealed")
	}
	if runtime.ChainHeight() <= r.RevealDeadline {
		panic("reveal window still open")
	}
	for _, b := range bets {
		if b.RoundID == roundID && !b.Resolved {
			reserved -= houseProfit(b.BetType, b.Stake)
			bankroll += b.Stake
			b.Resolved = true
		}
	}
	finalizeRound(r)
}

// ClaimHouseTimeout resolves a round whose house never revealed:
// revealed bets win automatically at full payout (the house cannot
// abort a losing round), unrevealed bets refund their stake. Anyone
// may call it; payouts go to the bettor addresses regardless.
func ClaimHouseTimeout(cur realm, roundID int) {
	r := mustRound(roundID)
	if r.Finalized {
		panic("round already finalized")
	}
	if r.HouseRevealed {
		panic("house already revealed")
	}
	if runtime.ChainHeight() <= r.RevealDeadline {
		panic("reveal window still open")
	}
	for _, b := range bets {
		if b.RoundID != roundID || b.Resolved {
			continue
		}
		liability := houseProfit(b.BetType, b.Stake)
		reserved -= liability
		b.Resolved = true
		if b.PlayerRevealed {
			b.Won = true
			b.Payout = b.Stake + liability
			bankroll -= liability
			houseBetsWon++
			housePaidOut += b.Payout
			sendUgnot(cur, b.Player, b.Payout)
		} else {
			b.Payout = b.Stake
			sendUgnot(cur, b.Player, b.Stake)
		}
	}
	r.Defaulted = true
	finalizeRound(r)
}

func settleBet(cur realm, r *HouseRound, b *Wager) {
	b.Roll = houseRoll(r.HouseSecret, b.Secret, r.ID, b.ID)
	liability := houseProfit(b.BetType, b.Stake)
	reserved -= liability
	b.Resolved = true
	if betWins(b.BetType, b.Roll) {
		b.Won = true
		b.Payout = b.Stake + liability
		bankroll -= liability
		houseBetsWon++
		housePaidOut += b.Payout
		sendUgnot(cur, b.Player, b.Payout)
	} else {
		bankroll += b.Stake
	}
}

func maybeFinalizeRound(r *HouseRound) {
	if r.Finalized || !r.HouseRevealed {
		return
	}
	for _, b := range bets {
		if b.RoundID == r.ID && !b.Resolved {
			return
		}
	}
	finalizeRound(r)
}

func finalizeRound(r *HouseRound) {
	r.Finalized = true
	houseRoundsPlayed++
	if activeRoundID == r.ID {
		activeRoundID = 0
	}
}

func mustRound(id int) *HouseRound {
	r, ok := rounds[id]
	if !ok {
		panic("no such round")
	}
	return r
}

func mustBet(id int) *Wager {
	b, ok := bets[id]
	if !ok {
		panic("no such bet")
	}
	return b
}

// Bankroll returns the house bankroll in ugnot (including amounts
// reserved for open bets).
func Bankroll() int64 { return bankroll }

// BetCommitment returns the commitment stored on-chain for a house bet,
// so the bettor's client can verify its secret (CommitOf(secret) ==
// BetCommitment(betID)) before broadcasting PlayerReveal.
func BetCommitment(betID int) string {
	return mustBet(betID).Commit
}

// HouseCommitment returns the house commitment stored on-chain for a
// round, so the keeper can verify its secret before HouseReveal.
func HouseCommitment(roundID int) string {
	return mustRound(roundID).HouseCommit
}

// ReservedLiability returns the total win profit reserved for
// unresolved house bets.
func ReservedLiability() int64 { return reserved }

// ActiveRound returns the active house round id, or 0 if none.
func ActiveRound() int { return activeRoundID }

// GetRound returns a one-line summary of a house round.
func GetRound(id int) string {
	r := mustRound(id)
	state := "betting"
	switch {
	case r.Defaulted:
		state = "house-defaulted"
	case r.Finalized:
		state = "finalized"
	case r.HouseRevealed:
		state = "house-revealed"
	case runtime.ChainHeight() > r.BetDeadline:
		state = "revealing"
	}
	return "round " + strconv.Itoa(r.ID) + " state " + state +
		" bet-deadline " + strconv.FormatInt(r.BetDeadline, 10) +
		" reveal-deadline " + strconv.FormatInt(r.RevealDeadline, 10)
}

// GetBet returns a one-line summary of a house bet.
func GetBet(id int) string {
	b := mustBet(id)
	return "bet " + strconv.Itoa(b.ID) + " round " + strconv.Itoa(b.RoundID) +
		" player " + b.Player.String() +
		" type " + strconv.Itoa(int(b.BetType)) +
		" stake " + strconv.FormatInt(b.Stake, 10) + "ugnot" +
		" roll " + strconv.Itoa(b.Roll) +
		" payout " + strconv.FormatInt(b.Payout, 10) + "ugnot"
}

// DuelCount returns how many duels have ever been opened. Duel ids
// are dense: valid ids run from 1 to DuelCount().
func DuelCount() int { return nextID - 1 }

// duelDeadlineText renders a duel's reveal deadline. An open duel has
// no reveal deadline yet — AcceptDuel sets it — so it renders as "-";
// the accept deadline is rendered separately (duelAcceptDeadlineText).
func duelDeadlineText(d *Duel) string {
	if d.Status == StatusOpen {
		return "-"
	}
	return strconv.FormatInt(d.Deadline, 10)
}

// duelAcceptDeadlineText renders the height by which an open duel must
// be accepted. It is shown only while the duel is open; once matched
// or settled the accept window no longer governs anything.
func duelAcceptDeadlineText(d *Duel) string {
	if d.Status != StatusOpen {
		return "-"
	}
	return strconv.FormatInt(d.AcceptDeadline, 10)
}

func duelOpponentText(d *Duel) string {
	if len(d.Opponent) == 0 {
		return "-"
	}
	return d.Opponent.String()
}

func duelRevealedText(d *Duel) string {
	c, o := "0", "0"
	if d.RevealedC {
		c = "1"
	}
	if d.RevealedO {
		o = "1"
	}
	return "revealedc " + c + " revealedo " + o
}

// ListDuels returns one summary line per duel for frontend discovery:
// "duel <id> challenger <addr> opponent <addr|-> stake <n>ugnot status
// <n> deadline <height|-> acceptdeadline <height|-> revealedc <0|1>
// revealedo <0|1>". deadline is the reveal deadline (shown once
// matched); acceptdeadline is the accept-by height (shown while open,
// so a client can count down the accept window and trigger the expiry
// refund). Ids are
// scanned ascending from 1 to DuelCount() (never map iteration order);
// status -1 matches every duel, otherwise 0 = open, 1 = matched,
// 2 = settled, and any other value matches nothing. offset counts
// results that already passed the filter; limit defaults to 20 and is
// capped at 50. Scanning stops as soon as the page is full.
func ListDuels(status int, offset int, limit int) string {
	if limit <= 0 {
		limit = 20
	}
	if limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	out := ""
	matched := 0
	taken := 0
	for id := 1; id < nextID && taken < limit; id++ {
		d := duels[id]
		if status != -1 && int(d.Status) != status {
			continue
		}
		if matched < offset {
			matched++
			continue
		}
		matched++
		taken++
		if out != "" {
			out += "\n"
		}
		out += "duel " + strconv.Itoa(d.ID) +
			" challenger " + d.Challenger.String() +
			" opponent " + duelOpponentText(d) +
			" stake " + strconv.FormatInt(d.Stake, 10) + "ugnot" +
			" status " + strconv.Itoa(int(d.Status)) +
			" deadline " + duelDeadlineText(d) +
			" acceptdeadline " + duelAcceptDeadlineText(d) +
			" " + duelRevealedText(d)
	}
	return out
}

// GetDuel returns a one-line summary of a duel. Addresses are chain-issued
// bech32 strings, not free-form input.
func GetDuel(id int) string {
	d := mustDuel(id)
	return "duel " + strconv.Itoa(d.ID) + " stake " + strconv.FormatInt(d.Stake, 10) +
		"ugnot status " + strconv.Itoa(int(d.Status)) + " winner " + d.Winner.String() +
		" challenger " + d.Challenger.String() +
		" opponent " + duelOpponentText(d) +
		" deadline " + duelDeadlineText(d) +
		" acceptdeadline " + duelAcceptDeadlineText(d) +
		" " + duelRevealedText(d)
}

// ---- v3: settled-result getters ----
//
// DuelResult and BetResult exist so a client can show the actual dice
// behind a settled game instead of only naming a winner — "provably
// fair" should be checkable by the player, not taken on faith.
//
// Both getters always answer in the same fixed token layout, with an
// explicit result sub-status derived realm-side from the stored
// state, so clients never have to guess how a game ended (a timeout
// refund is not a tie, and the line says so). Dice and sums are "-"
// when no roll ever happened; a client must never render dice for
// those states.
//
// Secret-exposure invariant: a secret is returned only after the
// game it belongs to is fully resolved AND that secret was actually
// revealed on-chain. In every other state the secret fields are "-"
// — in particular a lone revealed secret is never echoed back while
// its counterpart is still hidden and the game is live, even though
// the reveal transaction itself is public. Commitments are always
// shown: they are hashes, public from the moment they are posted.
// Secrets are hex-encoded (hex of the raw secret bytes) so arbitrary
// secret strings stay machine-parseable in the space-separated line;
// a client decodes the hex, then verifies CommitOf(secret) against
// the commitment fields and recomputes the dice from the documented
// stream. The whole line is self-verifying in one call.

// hexSecret renders a revealed secret as hex of its raw bytes.
func hexSecret(secret string) string {
	return hex.EncodeToString([]byte(secret))
}

// commitText renders a commitment field: the hash, or "-" when the
// side has not committed yet (the opponent of an open duel).
func commitText(commitment string) string {
	if commitment == "" {
		return "-"
	}
	return commitment
}

// duelResultStatus derives the result sub-status of a duel from its
// stored state. payPot is the only path that records a winner, so
// the cases are disjoint by construction:
//
//   - pending:      not terminal (open or matched)
//   - settled:      both revealed, higher roll took the pot
//   - tie:          both revealed, equal rolls, stakes refunded
//   - timeout-c/o:  settled by ClaimTimeout, only that side revealed
//   - timeout-none: matched, neither revealed, both stakes refunded
//   - cancelled:    settled before any opponent accepted — a
//     challenger cancel or an expiry refund. The two are
//     indistinguishable in stored state (the settlement height is
//     not recorded) and identical in effect: the challenger was
//     refunded pre-match. Clients should label this state
//     "Cancelled/expired — refunded".
func duelResultStatus(d *Duel) string {
	if d.Status != StatusSettled {
		return "pending"
	}
	switch {
	case d.RevealedC && d.RevealedO:
		if len(d.Winner) == 0 {
			return "tie"
		}
		return "settled"
	case d.RevealedC:
		return "timeout-c"
	case d.RevealedO:
		return "timeout-o"
	case len(d.Opponent) != 0:
		return "timeout-none"
	default:
		return "cancelled"
	}
}

// duelWinnerText renders the winner field: the winning address, or
// "-" when nobody won (pending, tie, refunds).
func duelWinnerText(d *Duel) string {
	if len(d.Winner) == 0 {
		return "-"
	}
	return d.Winner.String()
}

// duelSecretText renders one side's secret field: hex of the secret
// once the duel is settled and that side actually revealed, "-"
// otherwise. A timeout winner's secret is shown — it is already
// public in its reveal transaction and the duel is terminal — but a
// secret is never exposed while the duel is live.
func duelSecretText(d *Duel, revealed bool, secret string) string {
	if d.Status != StatusSettled || !revealed {
		return "-"
	}
	return hexSecret(secret)
}

// DuelResult returns the full result line for a duel:
//
//	"duel <id> result <status> dicec <a>+<b> sumc <n> diceo <c>+<d>
//	 sumo <n> winner <addr|-> secretc <hex|-> secreto <hex|->
//	 commitc <h> commito <h|->"
//
// <status> is the sub-status from duelResultStatus. Dice are
// recomputed with rollDice — the same derivation settle() used —
// and appear only for settled|tie, the only states where dice were
// rolled; every other state reports "-" dice because a timeout pot
// is won by revealing, not by rolling (with one secret missing the
// rolls are not even computable). Unknown ids panic like the other
// getters ("no such duel").
func DuelResult(id int) string {
	d := mustDuel(id)
	status := duelResultStatus(d)
	diceC, sumC, diceO, sumO := "-", "-", "-", "-"
	if status == "settled" || status == "tie" {
		c1, c2 := rollDice(d.SecretC, d.SecretO, "c")
		o1, o2 := rollDice(d.SecretC, d.SecretO, "o")
		diceC = strconv.Itoa(c1) + "+" + strconv.Itoa(c2)
		sumC = strconv.Itoa(c1 + c2)
		diceO = strconv.Itoa(o1) + "+" + strconv.Itoa(o2)
		sumO = strconv.Itoa(o1 + o2)
	}
	return "duel " + strconv.Itoa(d.ID) +
		" result " + status +
		" dicec " + diceC + " sumc " + sumC +
		" diceo " + diceO + " sumo " + sumO +
		" winner " + duelWinnerText(d) +
		" secretc " + duelSecretText(d, d.RevealedC, d.SecretC) +
		" secreto " + duelSecretText(d, d.RevealedO, d.SecretO) +
		" commitc " + commitText(d.CommitC) +
		" commito " + commitText(d.CommitO)
}

// betResultStatus derives the result sub-status of a house bet.
// Roll is set only by settleBet (2..12), so Roll == 0 means no dice
// were ever rolled and the cases are disjoint by construction:
//
//   - pending:           bet not resolved yet
//   - win:               settled by roll, bettor won
//   - lose:              settled by roll, bettor lost
//   - house-timeout-win: house never revealed, revealed bet paid in
//     full
//   - refund:            house never revealed, bettor never revealed,
//     stake returned
//   - forfeit:           house revealed, bettor never did, stake kept
//     by the bankroll
func betResultStatus(b *Wager) string {
	switch {
	case !b.Resolved:
		return "pending"
	case b.Won && b.Roll != 0:
		return "win"
	case b.Won:
		return "house-timeout-win"
	case b.Roll != 0:
		return "lose"
	case b.Payout == b.Stake:
		return "refund"
	default:
		return "forfeit"
	}
}

// betSecretText renders one side's secret field: hex of the secret
// once the bet is resolved and that side actually revealed, "-"
// otherwise — the same exposure invariant as DuelResult.
func betSecretText(b *Wager, revealed bool, secret string) string {
	if !b.Resolved || !revealed {
		return "-"
	}
	return hexSecret(secret)
}

// BetResult returns the full result line for a house bet:
//
//	"bet <id> result <status> round <r> type <n> stake <n>ugnot
//	 dice <a>+<b> sum <n> payout <n>ugnot secreth <hex|->
//	 secretp <hex|-> commith <h> commitp <h>"
//
// <status> is the sub-status from betResultStatus. The house table
// rolls ONE pair of dice per bet (derived from both secrets), so
// there is a single dice/sum pair, recomputed with houseRollDice —
// the same derivation settleBet() used — and "-" when no roll ever
// happened (house-default win/refund, forfeit, pending). Unknown
// ids panic like the other getters ("no such bet").
func BetResult(betID int) string {
	b := mustBet(betID)
	r := mustRound(b.RoundID)
	dice, sum := "-", "-"
	if b.Resolved && r.HouseRevealed && b.PlayerRevealed {
		d1, d2 := houseRollDice(r.HouseSecret, b.Secret, r.ID, b.ID)
		dice = strconv.Itoa(d1) + "+" + strconv.Itoa(d2)
		sum = strconv.Itoa(d1 + d2)
	}
	return "bet " + strconv.Itoa(b.ID) +
		" result " + betResultStatus(b) +
		" round " + strconv.Itoa(b.RoundID) +
		" type " + strconv.Itoa(int(b.BetType)) +
		" stake " + strconv.FormatInt(b.Stake, 10) + "ugnot" +
		" dice " + dice + " sum " + sum +
		" payout " + strconv.FormatInt(b.Payout, 10) + "ugnot" +
		" secreth " + betSecretText(b, r.HouseRevealed, r.HouseSecret) +
		" secretp " + betSecretText(b, b.PlayerRevealed, b.Secret) +
		" commith " + commitText(r.HouseCommit) +
		" commitp " + commitText(b.Commit)
}

// Render shows aggregate state for both modes, PvP duel first (the
// headline mode). All numbers are realm-computed; the path is attacker
// controlled and is never reflected into the output.
func Render(path string) string {
	open := 0
	matched := 0
	settled := 0
	for _, d := range duels {
		switch d.Status {
		case StatusOpen:
			open++
		case StatusMatched:
			matched++
		case StatusSettled:
			settled++
		}
	}
	out := "# Tavern Dice Duel\n\n"
	out += "## PvP duel (headline mode)\n\nProvably fair: both duelists escrow ugnot and commit a secret hash, then reveal; dice derive from both secrets. An open duel waits 90 blocks for an opponent; if none accepts, anyone can refund the challenger's stake. Higher two-dice sum wins the pot minus a 1% tavern fee; ties refund; a duelist who never reveals forfeits to the revealer.\n\n"
	out += "Duels played: " + strconv.Itoa(nextID-1) +
		" · open: " + strconv.Itoa(open) +
		" · in reveal: " + strconv.Itoa(matched) +
		" · settled: " + strconv.Itoa(settled) +
		" · tavern fee jar: " + strconv.FormatInt(feeJar, 10) + "ugnot\n"
	out += "\n## House table (second mode)\n\nPlay solo against the tavern bankroll. Each round the house pre-commits a secret hash before betting opens; you bet with your own secret commitment, and the two-dice roll derives from both secrets. If the house never reveals, revealed bets win automatically at full payout. Payouts (total return, stake included): Low (2-6) 2.3x, High (8-12) 2.3x, Seven 5.7x — a transparent house edge of about 4.2%. Every bet's win profit is reserved against the bankroll and capped at a quarter of the unreserved bankroll, so the table can always pay.\n\n"
	houseState := "no active round"
	if activeRoundID != 0 {
		r := rounds[activeRoundID]
		switch {
		case r.HouseRevealed:
			houseState = "round " + strconv.Itoa(r.ID) + " settling (house revealed)"
		case runtime.ChainHeight() > r.BetDeadline:
			houseState = "round " + strconv.Itoa(r.ID) + " in reveal phase"
		default:
			houseState = "round " + strconv.Itoa(r.ID) + " accepting bets"
		}
	}
	out += "Bankroll: " + strconv.FormatInt(bankroll, 10) + "ugnot" +
		" · reserved for open bets: " + strconv.FormatInt(reserved, 10) + "ugnot" +
		" · " + houseState +
		" · rounds played: " + strconv.Itoa(houseRoundsPlayed) +
		" · bets placed: " + strconv.Itoa(houseBetsPlaced) +
		" · bets won: " + strconv.Itoa(houseBetsWon) +
		" · paid to winners: " + strconv.FormatInt(housePaidOut, 10) + "ugnot\n"
	return out
}
