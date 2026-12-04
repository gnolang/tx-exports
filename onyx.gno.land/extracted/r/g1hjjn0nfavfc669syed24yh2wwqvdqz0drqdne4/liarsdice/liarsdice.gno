// Package liarsdice is Liar's Dice (Perudo), played at the Gnome Tavern,
// fully on-chain.
//
// Every player rolls dice hidden from the others, then players take turns
// bidding on how many dice of a face are on the whole table ("at least five
// 4s"). Each bid must beat the previous one. Instead of bidding, a player can
// call the last bidder a liar: all dice are revealed and whoever was wrong
// loses a die. The last gnome with dice wins the pot.
//
// Hidden dice on a public chain: commit-reveal
//
//  1. Commit: each player picks a random secret off-chain and sends only
//     sha256(secret). Nobody, not even the realm, knows the dice yet.
//  2. Once every commitment is in, the realm fixes a public round seed from
//     all commitments plus the block height and time of the last commit.
//     A player's dice are derived from sha256(seed + ":" + secret), so each
//     player can compute their own dice locally while everyone else only
//     sees a hash. Nobody could pick their dice: the secret was locked
//     before the seed existed.
//  3. Reveal: after a challenge, everyone publishes their secret. The realm
//     checks it against the commitment, recomputes every die and settles
//     the challenge. A player who refuses to reveal (or stalls at any step)
//     can be removed by anyone once the turn deadline passes.
package liarsdice

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	MinPlayers    = 2
	MaxPlayersCap = 6
	MaxDice       = 5
	MinTimeoutSec = 30
	MaxTimeoutSec = 86400
	MaxNameLen    = 32
	MaxStake      = 1_000_000_000_000 // 1M GNOT, sanity cap
	maxScan       = 300               // most recent tables scanned by read-only views
	denom         = "ugnot"
)

var (
	games   avl.Tree // zero-padded id -> *Game
	stats   avl.Tree // address string -> *Stats
	counter int
)

// ---------------------------------------------------------------------------
// Lobby

// NewGame opens a table and seats the caller. Attach the stake with -send
// (e.g. 1000000ugnot); every player then has to match it. Send nothing for
// a free game. Returns the game id.
func NewGame(cur realm, name string, maxPlayers int, startDice int, timeoutSec int) int {
	caller := cur.Previous()
	// Payment guard: OriginSend() only describes coins that really reached
	// this realm when the caller is a direct EOA call (maketx call). Keep the
	// IsUserCall check and the amount check together.
	if !caller.IsUserCall() {
		panic("only direct user calls (maketx call) can open a table")
	}
	stake := sentUgnot()

	name = checkName(name)
	if maxPlayers < MinPlayers || maxPlayers > MaxPlayersCap {
		panic("maxPlayers must be between 2 and 6")
	}
	if startDice < 1 || startDice > MaxDice {
		panic("startDice must be between 1 and 5")
	}
	if timeoutSec < MinTimeoutSec || timeoutSec > MaxTimeoutSec {
		panic("timeoutSec must be between 30 and 86400")
	}

	counter++
	g := &Game{
		ID:         counter,
		Name:       name,
		Creator:    caller.Address(),
		MaxPlayers: maxPlayers,
		StartDice:  startDice,
		TimeoutSec: int64(timeoutSec),
		Stake:      stake,
		Pot:        stake,
		Phase:      PhaseLobby,
		Winner:     -1,
		Challenger: -1,
		CreatedAt:  now(),
	}
	g.Players = append(g.Players, &Player{Addr: caller.Address(), Dice: startDice})
	games.Set(gameKey(g.ID), g)
	chain.Emit("NewGame", "id", strconv.Itoa(g.ID), "creator", caller.Address().String(), "stake", strconv.FormatInt(stake, 10))
	return g.ID
}

// Join takes a seat at an open table. Attach exactly the table's stake.
func Join(cur realm, id int) {
	caller := cur.Previous()
	// Payment guard, see NewGame.
	if !caller.IsUserCall() {
		panic("only direct user calls (maketx call) can join")
	}
	g := mustGame(id)
	if g.Phase != PhaseLobby {
		panic("this table has already started")
	}
	if sentUgnot() != g.Stake {
		panic("you must send exactly the table stake: " + strconv.FormatInt(g.Stake, 10) + denom)
	}
	if g.seatOf(caller.Address()) >= 0 {
		panic("you are already seated at this table")
	}
	if len(g.Players) >= g.MaxPlayers {
		panic("this table is full")
	}
	g.Players = append(g.Players, &Player{Addr: caller.Address(), Dice: g.StartDice})
	g.Pot += g.Stake
	chain.Emit("Join", "id", strconv.Itoa(id), "player", caller.Address().String())
}

// Leave gives back your seat (and stake) before the game starts.
// The creator cannot leave: use Cancel instead.
func Leave(cur realm, id int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseLobby {
		panic("you can only leave before the game starts")
	}
	seat := g.seatOf(addr)
	if seat < 0 {
		panic("you are not seated at this table")
	}
	if addr == g.Creator {
		panic("the creator cannot leave, cancel the table instead")
	}
	g.Players = append(g.Players[:seat], g.Players[seat+1:]...)
	g.Pot -= g.Stake
	send(cur, addr, g.Stake)
	chain.Emit("Leave", "id", strconv.Itoa(id), "player", addr.String())
}

// Cancel closes a table that has not started and refunds every stake.
// Only the creator can cancel.
func Cancel(cur realm, id int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseLobby {
		panic("only a table in the lobby can be cancelled")
	}
	if addr != g.Creator {
		panic("only the creator can cancel this table")
	}
	g.Phase = PhaseCancelled
	g.FinishedAt = now()
	for _, p := range g.Players {
		g.Pot -= g.Stake
		send(cur, p.Addr, g.Stake)
	}
	chain.Emit("Cancel", "id", strconv.Itoa(id))
}

// Start begins the first round. Only the creator can start, with 2+ players.
func Start(cur realm, id int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseLobby {
		panic("this table has already started")
	}
	if addr != g.Creator {
		panic("only the creator can start the game")
	}
	if len(g.Players) < MinPlayers {
		panic("at least 2 players are needed")
	}
	g.Starter = 0
	g.startRound()
	chain.Emit("Start", "id", strconv.Itoa(id), "players", strconv.Itoa(len(g.Players)))
}

// ---------------------------------------------------------------------------
// Playing

// Commit locks in your secret for this round: send hex(sha256(secret)),
// where secret is a random string you keep to yourself (the web app does
// this for you). Your dice are sha256(seed + ":" + secret), known once
// everyone has committed.
func Commit(cur realm, id int, hash string) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseCommit {
		panic("not in the commit phase")
	}
	seat := g.mustAliveSeat(addr)
	p := g.Players[seat]
	if p.Commit != "" {
		panic("you already committed this round")
	}
	if !isHex64(hash) {
		panic("commitment must be 64 lowercase hex characters (sha256)")
	}
	for _, o := range g.Players {
		if o.Commit == hash {
			panic("this commitment is already used")
		}
	}
	p.Commit = hash

	if g.allCommitted() {
		g.Seed = g.computeSeed()
		g.Phase = PhaseBidding
		g.Turn = g.Starter
		g.Bids = nil
		g.Challenger = -1
		g.Deadline = now() + g.TimeoutSec
		chain.Emit("Seed", "id", strconv.Itoa(id), "round", strconv.Itoa(g.Round), "seed", g.Seed)
	}
}

// Bid claims there are at least qty dice showing face (1-6) on the whole
// table. Ones are wild. A bid must raise the quantity, or keep it and raise
// the face.
func Bid(cur realm, id int, qty int, face int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseBidding {
		panic("not in the bidding phase")
	}
	seat := g.mustAliveSeat(addr)
	if seat != g.Turn {
		panic("it is not your turn")
	}
	if face < 1 || face > 6 {
		panic("face must be between 1 and 6")
	}
	if qty < 1 || qty > g.diceInPlay() {
		panic("quantity must be between 1 and the number of dice on the table (" + strconv.Itoa(g.diceInPlay()) + ")")
	}
	if n := len(g.Bids); n > 0 {
		last := g.Bids[n-1]
		if !(qty > last.Qty || (qty == last.Qty && face > last.Face)) {
			panic("your bid must beat " + strconv.Itoa(last.Qty) + " x " + strconv.Itoa(last.Face))
		}
	}
	g.Bids = append(g.Bids, Claim{Seat: seat, Qty: qty, Face: face})
	g.Turn = g.nextAlive(seat)
	g.Deadline = now() + g.TimeoutSec
	chain.Emit("Bid", "id", strconv.Itoa(id), "player", addr.String(), "qty", strconv.Itoa(qty), "face", strconv.Itoa(face))
}

// Challenge calls the last bidder a liar. Everyone then reveals.
func Challenge(cur realm, id int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseBidding {
		panic("not in the bidding phase")
	}
	seat := g.mustAliveSeat(addr)
	if seat != g.Turn {
		panic("it is not your turn")
	}
	if len(g.Bids) == 0 {
		panic("there is no bid to challenge yet")
	}
	g.Challenger = seat
	g.Phase = PhaseReveal
	g.Deadline = now() + g.TimeoutSec
	chain.Emit("Challenge", "id", strconv.Itoa(id), "player", addr.String())
}

// Reveal publishes your secret after a challenge. The realm checks it
// against your commitment and recomputes your dice.
func Reveal(cur realm, id int, secret string) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseReveal {
		panic("not in the reveal phase")
	}
	seat := g.mustAliveSeat(addr)
	p := g.Players[seat]
	if p.Revealed {
		panic("you already revealed")
	}
	if len(secret) == 0 || len(secret) > 128 {
		panic("invalid secret")
	}
	if hashHex(secret) != p.Commit {
		panic("secret does not match your commitment")
	}
	p.Faces = RollDice(g.Seed, secret, p.Dice)
	p.Revealed = true
	chain.Emit("Reveal", "id", strconv.Itoa(id), "player", addr.String())

	if g.allRevealed() {
		g.settleChallenge(cur)
	}
}

// Timeout removes the players who are stalling once the deadline has
// passed: those who did not commit, the player whose turn it is, or those
// who did not reveal. Anyone can call it. The round then restarts.
func Timeout(cur realm, id int) {
	g := mustGame(id)
	if g.Phase != PhaseCommit && g.Phase != PhaseBidding && g.Phase != PhaseReveal {
		panic("nothing to time out")
	}
	if now() <= g.Deadline {
		panic("the deadline has not passed yet")
	}
	var offenders []int
	for i, p := range g.Players {
		if !p.alive() {
			continue
		}
		switch g.Phase {
		case PhaseCommit:
			if p.Commit == "" {
				offenders = append(offenders, i)
			}
		case PhaseBidding:
			if i == g.Turn {
				offenders = append(offenders, i)
			}
		case PhaseReveal:
			if !p.Revealed {
				offenders = append(offenders, i)
			}
		}
	}
	g.removeAndRestart(cur, offenders, "timeout")
	chain.Emit("Timeout", "id", strconv.Itoa(id))
}

// Forfeit leaves a running game. You lose your dice and your stake.
func Forfeit(cur realm, id int) {
	addr := cur.Previous().Address()
	g := mustGame(id)
	if g.Phase != PhaseCommit && g.Phase != PhaseBidding && g.Phase != PhaseReveal {
		panic("the game is not running")
	}
	seat := g.mustAliveSeat(addr)
	g.removeAndRestart(cur, []int{seat}, "forfeit")
	chain.Emit("Forfeit", "id", strconv.Itoa(id), "player", addr.String())
}

// ---------------------------------------------------------------------------
// Dice

// RollDice derives n dice (1-6) from a round seed and a player's secret.
// It is exported so anyone can check the math; the web app uses the same
// formula in JavaScript to show you your own dice.
func RollDice(seed, secret string, n int) []int {
	sum := sha256.Sum256([]byte(seed + ":" + secret))
	faces := make([]int, n)
	for i := 0; i < n; i++ {
		v := int(sum[2*i])<<8 | int(sum[2*i+1])
		faces[i] = v%6 + 1
	}
	return faces
}

// CommitmentOf returns hex(sha256(secret)), the value to pass to Commit.
func CommitmentOf(secret string) string { return hashHex(secret) }

// ---------------------------------------------------------------------------
// Internals

func (g *Game) startRound() {
	g.Round++
	g.TotalRounds++
	g.Phase = PhaseCommit
	g.Seed = ""
	g.Bids = nil
	g.Challenger = -1
	for _, p := range g.Players {
		p.Commit = ""
		p.Revealed = false
		p.Faces = nil
	}
	if !g.Players[g.Starter].alive() {
		g.Starter = g.nextAlive(g.Starter)
	}
	g.Turn = g.Starter
	g.Deadline = now() + g.TimeoutSec
}

func (g *Game) settleChallenge(cur realm) {
	bid := g.Bids[len(g.Bids)-1]
	count := 0
	out := &Outcome{
		Round:      g.Round,
		Kind:       "challenge",
		Bid:        bid,
		Challenger: g.Challenger,
	}
	for i, p := range g.Players {
		if !p.alive() {
			continue
		}
		out.Seats = append(out.Seats, i)
		out.Faces = append(out.Faces, p.Faces)
		for _, f := range p.Faces {
			if f == bid.Face || (f == 1 && bid.Face != 1) {
				count++
			}
		}
	}
	out.Count = count

	loser := g.Challenger
	if count < bid.Qty {
		loser = bid.Seat // the bidder lied
		g.stat(g.Players[g.Challenger].Addr).CaughtLiars++
		g.stat(g.Players[bid.Seat].Addr).Caught++
	}
	out.Loser = loser
	lp := g.Players[loser]
	lp.Dice--
	if lp.Dice == 0 {
		lp.Eliminated = true
		g.Ranking = append(g.Ranking, loser)
		out.Out = append(out.Out, loser)
	}
	g.History = append(g.History, out)
	chain.Emit("Settle", "id", strconv.Itoa(g.ID), "round", strconv.Itoa(g.Round), "count", strconv.Itoa(count), "loser", lp.Addr.String())

	// The loser opens the next round (or the next player if they are out).
	g.Starter = loser
	if g.aliveCount() <= 1 {
		g.finish(cur)
		return
	}
	g.startRound()
}

func (g *Game) removeAndRestart(cur realm, seats []int, kind string) {
	out := &Outcome{Round: g.Round, Kind: kind, Challenger: -1, Loser: -1}
	for _, s := range seats {
		p := g.Players[s]
		p.Dice = 0
		p.Eliminated = true
		p.Forfeited = true
		g.Ranking = append(g.Ranking, s)
		out.Out = append(out.Out, s)
	}
	g.History = append(g.History, out)
	if g.aliveCount() <= 1 {
		g.finish(cur)
		return
	}
	g.startRound()
}

func (g *Game) finish(cur realm) {
	g.Phase = PhaseFinished
	g.FinishedAt = now()
	g.Deadline = 0
	g.Winner = -1
	for i, p := range g.Players {
		if p.alive() {
			g.Winner = i
		}
		g.stat(p.Addr).Played++
	}
	if g.Winner >= 0 {
		w := g.Players[g.Winner]
		g.Ranking = append(g.Ranking, g.Winner)
		st := g.stat(w.Addr)
		st.Wins++
		st.Earned += g.Pot
		pot := g.Pot
		g.Pot = 0
		send(cur, w.Addr, pot)
		chain.Emit("Winner", "id", strconv.Itoa(g.ID), "player", w.Addr.String(), "pot", strconv.FormatInt(pot, 10))
		return
	}
	// Nobody left (everyone stalled at once): refund the stakes.
	for _, p := range g.Players {
		g.Pot -= g.Stake
		send(cur, p.Addr, g.Stake)
	}
}

func (g *Game) computeSeed() string {
	data := "liarsdice|" + strconv.Itoa(g.ID) + "|" + strconv.Itoa(g.Round) +
		"|" + strconv.FormatInt(runtime.ChainHeight(), 10) +
		"|" + strconv.FormatInt(time.Now().UnixNano(), 10)
	for _, p := range g.Players {
		data += "|" + p.Commit
	}
	return hashHex(data)
}

func (g *Game) seatOf(addr address) int {
	for i, p := range g.Players {
		if p.Addr == addr {
			return i
		}
	}
	return -1
}

func (g *Game) mustAliveSeat(addr address) int {
	seat := g.seatOf(addr)
	if seat < 0 {
		panic("you are not playing at this table")
	}
	if !g.Players[seat].alive() {
		panic("you are out of this game")
	}
	return seat
}

func (g *Game) nextAlive(seat int) int {
	n := len(g.Players)
	for i := 1; i <= n; i++ {
		s := (seat + i) % n
		if g.Players[s].alive() {
			return s
		}
	}
	return seat
}

func (g *Game) aliveCount() int {
	c := 0
	for _, p := range g.Players {
		if p.alive() {
			c++
		}
	}
	return c
}

func (g *Game) diceInPlay() int {
	c := 0
	for _, p := range g.Players {
		if p.alive() {
			c += p.Dice
		}
	}
	return c
}

func (g *Game) allCommitted() bool {
	for _, p := range g.Players {
		if p.alive() && p.Commit == "" {
			return false
		}
	}
	return true
}

func (g *Game) allRevealed() bool {
	for _, p := range g.Players {
		if p.alive() && !p.Revealed {
			return false
		}
	}
	return true
}

func (g *Game) stat(addr address) *Stats {
	if v := stats.Get(addr.String()); v != nil {
		return v.(*Stats)
	}
	st := &Stats{Addr: addr}
	stats.Set(addr.String(), st)
	return st
}

func mustGame(id int) *Game {
	v := games.Get(gameKey(id))
	if v == nil {
		panic("game not found: " + strconv.Itoa(id))
	}
	return v.(*Game)
}

func getGame(id int) *Game {
	v := games.Get(gameKey(id))
	if v == nil {
		return nil
	}
	return v.(*Game)
}

func gameKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	var amount int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("only " + denom + " can be staked")
		}
		amount += c.Amount
	}
	if amount < 0 || amount > MaxStake {
		panic("invalid stake")
	}
	return amount
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func checkName(name string) string {
	if len(name) == 0 {
		name = "Gnome table"
	}
	if len(name) > MaxNameLen {
		panic("name is too long (32 characters max)")
	}
	for _, c := range name {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '-' || c == '\'' || c == '!' || c == '.'
		if !ok {
			panic("name can only use letters, digits, spaces and - ' ! .")
		}
	}
	return name
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func hashHex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func now() int64 { return time.Now().Unix() }
