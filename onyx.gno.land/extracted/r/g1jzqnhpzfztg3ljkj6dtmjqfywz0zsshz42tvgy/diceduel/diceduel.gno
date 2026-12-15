// Package diceduel implements Tavern Dice Duel — a commit-reveal dice
// duel realm for the Gnome Tavern Hackathon (Gno.land, DoraHacks).
//
// Two players stake the same amount of test-GNOT. Each commits to a
// secret (sha256 hex) up front, then reveals it. The dice are derived
// from BOTH secrets, so neither player can pick the outcome after
// seeing the other's secret: the last revealer's secret was already
// fixed by their commitment. Higher die wins the whole pot; a tie
// refunds both stakes. A player who commits but never reveals
// forfeits the pot to the player who did reveal, after the reveal
// window (1h block time) passes.
//
// Flow:
//  1. CreateDuel(commit) -send <stake>ugnot   -> duel OPEN
//  2. JoinDuel(id, commit) -send <stake>ugnot -> COMMITTED, reveal window starts
//  3. Reveal(id, secret) x2                   -> SETTLED (or DRAW on tie)
//  4. CancelDuel(id)                          -> creator only, while OPEN, refund
//  5. ClaimForfeit(id)                        -> revealer takes pot if rival never reveals
//  6. RefundExpired(id)                       -> nobody revealed, both refunded
//
// Payment safety follows docs/resources/effective-gno.md ("Verifying
// inbound Coin payments"): every state-changing function requires a
// direct user call (cur.Previous().IsUserCall()) paired with an
// unsafe.OriginSend() amount check, so an intermediate code realm or
// a `maketx run` ephemeral realm cannot fake the escrow receipt.
// Payouts use a BankerTypeRealmSend banker from the realm's own
// address, after all state mutations (strict CEI).
package diceduel

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// DenomUGNOT is the only accepted coin denomination.
const DenomUGNOT = "ugnot"

// MinStake is the smallest duel stake: 0.1 GNOT.
const MinStake = 100000

// MaxStake is the largest duel stake: 10 GNOT.
const MaxStake = 10000000

// RevealWindow is how long players have to reveal after both committed.
const RevealWindow = time.Hour

// MaxSecretLen bounds the revealed secret (keeps gas bounded).
const MaxSecretLen = 64

// DuelStatus is the lifecycle state of one duel.
type DuelStatus int

const (
	StatusOpen DuelStatus = iota
	StatusCommitted
	StatusSettled
	StatusDraw
	StatusCancelled
	StatusForfeited
)

// String renders the status for Render()/query output.
func (s DuelStatus) String() string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusCommitted:
		return "COMMITTED"
	case StatusSettled:
		return "SETTLED"
	case StatusDraw:
		return "DRAW"
	case StatusCancelled:
		return "CANCELLED"
	case StatusForfeited:
		return "FORFEITED"
	default:
		return "UNKNOWN"
	}
}

// Duel is one dice duel between two players.
type Duel struct {
	ID             int
	Creator        address
	Opponent       address
	CreatorCommit  string
	OpponentCommit string
	CreatorSecret  string // "" until revealed
	OpponentSecret string // "" until revealed
	Stake          int64
	CreatedAt      time.Time
	RevealDeadline time.Time // set when the opponent joins
	Status         DuelStatus
	Winner         address // zero until settled/forfeited
	DieCreator     int     // 0 until settled
	DieOpponent    int     // 0 until settled
}

var (
	duels        map[int]*Duel
	duelOrder    []int
	nextDuelID   int
	wins         map[address]int
	played       map[address]int
	totalWagered int64
	totalSettled int
)

func init() {
	duels = make(map[int]*Duel)
	duelOrder = make([]int, 0)
	wins = make(map[address]int)
	played = make(map[address]int)
}

// hashSecret returns the hex sha256 of a secret. Players compute the
// same value off-chain (e.g. `echo -n <secret> | sha256sum`) and pass
// it as their commitment.
func hashSecret(secret string) string {
	h := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(h[:])
}

// dice derives both dice from the two revealed secrets. Both secrets
// feed both dice, so neither player controls the outcome alone.
func dice(secretA, secretB string) (int, int) {
	h := sha256.Sum256([]byte(secretA + ":" + secretB))
	return int(h[0])%6 + 1, int(h[1])%6 + 1
}

// validCommit checks a commitment is a 64-char lowercase hex string.
func validCommit(commit string) bool {
	if len(commit) != 64 {
		return false
	}
	for i := 0; i < len(commit); i++ {
		c := commit[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// mustGetDuel returns the duel or panics.
func mustGetDuel(id int) *Duel {
	d, ok := duels[id]
	if !ok {
		panic("duel not found")
	}
	return d
}

// pay sends ugnot from the realm's own address to `to`.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(DenomUGNOT, amount)))
}

// CreateDuel opens a duel and escrows the attached stake. Returns the duel id.
// Call with -send, e.g. `gnokey maketx call ... -send 1000000ugnot`.
func CreateDuel(cur realm, commit string) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	if !validCommit(commit) {
		panic("commit must be a 64-char lowercase hex sha256")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT {
		panic("attach exactly one coin: ugnot")
	}
	stake := sent[0].Amount
	if stake < MinStake {
		panic("stake below minimum 0.1 GNOT")
	}
	if stake > MaxStake {
		panic("stake above maximum 10 GNOT")
	}
	creator := cur.Previous().Address()
	nextDuelID++
	d := &Duel{
		ID:            nextDuelID,
		Creator:       creator,
		CreatorCommit: commit,
		Stake:         stake,
		CreatedAt:     time.Now(),
		Status:        StatusOpen,
	}
	duels[d.ID] = d
	duelOrder = append(duelOrder, d.ID)
	totalWagered += stake
	return d.ID
}

// JoinDuel joins an open duel as the opponent, escrowing the same stake.
func JoinDuel(cur realm, id int, commit string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	d := mustGetDuel(id)
	if d.Status != StatusOpen {
		panic("duel is not open")
	}
	opponent := cur.Previous().Address()
	if opponent == d.Creator {
		panic("creator cannot join their own duel")
	}
	if !validCommit(commit) {
		panic("commit must be a 64-char lowercase hex sha256")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT {
		panic("attach exactly one coin: ugnot")
	}
	if sent[0].Amount != d.Stake {
		panic("stake must equal the creator's stake")
	}
	d.Opponent = opponent
	d.OpponentCommit = commit
	d.Status = StatusCommitted
	d.RevealDeadline = time.Now().Add(RevealWindow)
	totalWagered += d.Stake
}

// Reveal discloses a player's secret. When both secrets are revealed
// the duel settles immediately. Returns a short human-readable result.
func Reveal(cur realm, id int, secret string) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	d := mustGetDuel(id)
	if d.Status != StatusCommitted {
		panic("duel is not awaiting reveals")
	}
	if len(secret) == 0 || len(secret) > MaxSecretLen {
		panic("secret must be 1-64 chars")
	}
	caller := cur.Previous().Address()
	isCreator := caller == d.Creator
	isOpponent := caller == d.Opponent
	if !isCreator && !isOpponent {
		panic("only the two duelists may reveal")
	}
	if isCreator {
		if d.CreatorSecret != "" {
			panic("creator already revealed")
		}
		if hashSecret(secret) != d.CreatorCommit {
			panic("secret does not match creator commitment")
		}
		d.CreatorSecret = secret
	} else {
		if d.OpponentSecret != "" {
			panic("opponent already revealed")
		}
		if hashSecret(secret) != d.OpponentCommit {
			panic("secret does not match opponent commitment")
		}
		d.OpponentSecret = secret
	}
	if d.CreatorSecret != "" && d.OpponentSecret != "" {
		settle(cur, d)
		return "both revealed — " + duelResult(d)
	}
	return "secret recorded, waiting for the other player"
}

// settle computes the dice and pays out. State is mutated before any
// coin transfer (strict CEI).
func settle(cur realm, d *Duel) {
	dieA, dieB := dice(d.CreatorSecret, d.OpponentSecret)
	d.DieCreator = dieA
	d.DieOpponent = dieB
	played[d.Creator]++
	played[d.Opponent]++
	totalSettled++
	pot := d.Stake * 2
	if dieA == dieB {
		d.Status = StatusDraw
		pay(cur, d.Creator, d.Stake)
		pay(cur, d.Opponent, d.Stake)
		return
	}
	d.Status = StatusSettled
	if dieA > dieB {
		d.Winner = d.Creator
		wins[d.Creator]++
		pay(cur, d.Creator, pot)
	} else {
		d.Winner = d.Opponent
		wins[d.Opponent]++
		pay(cur, d.Opponent, pot)
	}
}

// duelResult describes the settled outcome in one line.
func duelResult(d *Duel) string {
	if d.Status == StatusDraw {
		return "draw " + strconv.Itoa(d.DieCreator) + "-" + strconv.Itoa(d.DieOpponent) + ", stakes refunded"
	}
	return "winner " + d.Winner.String() + " (" + strconv.Itoa(d.DieCreator) + "-" + strconv.Itoa(d.DieOpponent) + ")"
}

// CancelDuel refunds the creator's stake while the duel is still open.
// Returns the refunded amount.
func CancelDuel(cur realm, id int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	d := mustGetDuel(id)
	if d.Status != StatusOpen {
		panic("only an open duel can be cancelled")
	}
	if cur.Previous().Address() != d.Creator {
		panic("only the creator may cancel")
	}
	d.Status = StatusCancelled
	pay(cur, d.Creator, d.Stake)
	return d.Stake
}

// ClaimForfeit lets the player who DID reveal take the whole pot when
// the reveal window has passed and the rival never revealed.
// Returns the amount claimed.
func ClaimForfeit(cur realm, id int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	d := mustGetDuel(id)
	if d.Status != StatusCommitted {
		panic("duel is not awaiting reveals")
	}
	if !time.Now().After(d.RevealDeadline) {
		panic("reveal window has not passed yet")
	}
	caller := cur.Previous().Address()
	creatorRevealed := d.CreatorSecret != ""
	opponentRevealed := d.OpponentSecret != ""
	if creatorRevealed && opponentRevealed {
		panic("both players revealed, duel already settled")
	}
	if !creatorRevealed && !opponentRevealed {
		panic("nobody revealed — use RefundExpired instead")
	}
	var winner address
	if creatorRevealed && caller == d.Creator {
		winner = d.Creator
	} else if opponentRevealed && caller == d.Opponent {
		winner = d.Opponent
	} else {
		panic("only the player who revealed may claim the forfeit")
	}
	d.Status = StatusForfeited
	d.Winner = winner
	played[d.Creator]++
	played[d.Opponent]++
	totalSettled++
	pot := d.Stake * 2
	pay(cur, winner, pot)
	return pot
}

// RefundExpired refunds both stakes when the reveal window passed and
// neither player revealed. Anyone may call it.
func RefundExpired(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user call (maketx call) accepted")
	}
	d := mustGetDuel(id)
	if d.Status != StatusCommitted {
		panic("duel is not awaiting reveals")
	}
	if !time.Now().After(d.RevealDeadline) {
		panic("reveal window has not passed yet")
	}
	if d.CreatorSecret != "" || d.OpponentSecret != "" {
		panic("a player revealed — use ClaimForfeit instead")
	}
	d.Status = StatusCancelled
	pay(cur, d.Creator, d.Stake)
	pay(cur, d.Opponent, d.Stake)
}

// --- Queries (no coins move) ---

// DuelCount returns the number of duels ever created.
func DuelCount() int {
	return nextDuelID
}

// GetDuel returns one duel as a readable multi-line string.
func GetDuel(id int) string {
	d := mustGetDuel(id)
	var b strings.Builder
	b.WriteString("Duel #" + strconv.Itoa(d.ID) + " [" + d.Status.String() + "]\n")
	b.WriteString("  stake: " + strconv.FormatInt(d.Stake, 10) + " ugnot\n")
	b.WriteString("  creator: " + d.Creator.String() + "\n")
	b.WriteString("  opponent: " + d.Opponent.String() + "\n")
	b.WriteString("  created: " + d.CreatedAt.Format(time.RFC3339) + "\n")
	if d.Status == StatusCommitted {
		b.WriteString("  reveal deadline: " + d.RevealDeadline.Format(time.RFC3339) + "\n")
		b.WriteString("  creator revealed: " + boolStr(d.CreatorSecret != "") + "\n")
		b.WriteString("  opponent revealed: " + boolStr(d.OpponentSecret != "") + "\n")
	}
	if d.Status == StatusSettled || d.Status == StatusDraw || d.Status == StatusForfeited {
		b.WriteString("  dice: " + strconv.Itoa(d.DieCreator) + "-" + strconv.Itoa(d.DieOpponent) + "\n")
		b.WriteString("  winner: " + d.Winner.String() + "\n")
	}
	return b.String()
}

// ListDuels returns all duels, newest last, one line each.
func ListDuels() string {
	if len(duelOrder) == 0 {
		return "No duels yet. Create one with CreateDuel!"
	}
	var b strings.Builder
	for _, id := range duelOrder {
		d := duels[id]
		b.WriteString("#" + strconv.Itoa(d.ID) + " [" + d.Status.String() + "] " +
			strconv.FormatInt(d.Stake, 10) + " ugnot, creator " + shortAddr(d.Creator) +
			" vs " + shortAddr(d.Opponent))
		if d.Status == StatusSettled || d.Status == StatusDraw {
			b.WriteString(", dice " + strconv.Itoa(d.DieCreator) + "-" + strconv.Itoa(d.DieOpponent))
		}
		b.WriteString("\n")
	}
	return b.String()
}

// Stats returns global counters.
func Stats() string {
	return "duels: " + strconv.Itoa(nextDuelID) +
		", settled: " + strconv.Itoa(totalSettled) +
		", total wagered: " + strconv.FormatInt(totalWagered, 10) + " ugnot"
}

// Leaderboard returns the top players by wins, best first.
func Leaderboard() string {
	if len(wins) == 0 && len(played) == 0 {
		return "No duels settled yet."
	}
	// Collect every player who played.
	players := make([]address, 0, len(played))
	for a := range played {
		players = append(players, a)
	}
	// Selection sort by wins desc, then played desc (tiny N).
	for i := 0; i < len(players); i++ {
		for j := i + 1; j < len(players); j++ {
			if wins[players[j]] > wins[players[i]] ||
				(wins[players[j]] == wins[players[i]] && played[players[j]] > played[players[i]]) {
				players[i], players[j] = players[j], players[i]
			}
		}
	}
	var b strings.Builder
	limit := 5
	if len(players) < limit {
		limit = len(players)
	}
	for i := 0; i < limit; i++ {
		a := players[i]
		b.WriteString(strconv.Itoa(i+1) + ". " + a.String() +
			" — " + strconv.Itoa(wins[a]) + "W / " + strconv.Itoa(played[a]) + " played\n")
	}
	return b.String()
}

// WinsOf returns the win count for an address (query helper).
func WinsOf(a address) int {
	return wins[a]
}

// PlayedOf returns the duels-played count for an address.
func PlayedOf(a address) int {
	return played[a]
}

func boolStr(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// Render is the on-chain UI: gnoweb renders this Markdown.
// Only IDs, addresses, amounts and statuses are shown — no free-form
// user strings are ever rendered (see gno-security-guide: Render
// input is attacker-controlled).
func Render(path string) string {
	if path != "" && path != "/" {
		// Detail page: /<id>
		idStr := strings.TrimPrefix(path, "/")
		id, err := strconv.Atoi(idStr)
		if err != nil {
			return "# Tavern Dice Duel\n\nUnknown duel."
		}
		d, ok := duels[id]
		if !ok {
			return "# Tavern Dice Duel\n\nUnknown duel."
		}
		return "# Duel #" + strconv.Itoa(d.ID) + "\n\n" + GetDuel(d.ID)
	}
	var b strings.Builder
	b.WriteString("# 🎲 Tavern Dice Duel\n\n")
	b.WriteString("Commit-reveal dice duels on Gno.land. Stake test-GNOT, commit a secret, reveal it — higher die takes the pot.\n\n")
	b.WriteString("## How to play\n\n")
	b.WriteString("1. Pick a secret, commit its sha256: `echo -n <secret> | sha256sum`\n")
	b.WriteString("2. `CreateDuel(<commit>)` with `-send <stake>ugnot`\n")
	b.WriteString("3. Opponent joins with `JoinDuel(<id>, <commit>)` and the same stake\n")
	b.WriteString("4. Both reveal with `Reveal(<id>, <secret>)` — higher die wins the pot\n")
	b.WriteString("5. Tie refunds both stakes. No reveal in 1h? The revealer claims the pot via `ClaimForfeit`.\n\n")
	b.WriteString("## Stats\n\n" + Stats() + "\n\n")
	b.WriteString("## Leaderboard\n\n" + Leaderboard() + "\n\n")
	b.WriteString("## Duels\n\n" + ListDuels() + "\n")
	return b.String()
}
