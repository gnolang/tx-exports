// Package kifora is a realm where anyone can play the game of Go on
// Gno.land: open a challenge (optionally with a GNOT stake held in
// escrow), play every move as a transaction, agree on dead stones, and
// get paid out automatically. Rules live in the goban package.
package kifora

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
)

// Status of a match.
type Status uint8

const (
	Open      Status = 0 // waiting for an opponent
	Active    Status = 1 // being played (or scored)
	Done      Status = 2 // finished, stakes settled
	Cancelled Status = 3 // withdrawn before anyone accepted
)

func (s Status) String() string {
	switch s {
	case Open:
		return "open"
	case Active:
		return "active"
	case Done:
		return "finished"
	}
	return "cancelled"
}

const (
	denom          = "ugnot"
	maxStake       = int64(1_000_000_000_000) // 1M GNOT, sanity cap
	minTimeoutMins = 5
	maxTimeoutMins = 7 * 24 * 60
	startRating    = 1500
	eloK           = 32
)

// Match wraps a goban.Game with players, stakes and clocks.
type Match struct {
	ID          int
	Creator     address
	Invitee     address // empty: anyone may accept
	ColorChoice string  // "black", "white" or "random"
	Black       address
	White       address
	Size        int
	KomiHalf    int
	Stake       int64 // ugnot paid in by EACH player
	TimeoutSec  int64 // max time per move before the opponent may claim
	Status      Status
	Game        *goban.Game
	CreatedAt   time.Time
	StartedAt   time.Time
	LastMoveAt  time.Time
	EndedAt     time.Time
	Winner      address
	Payout      int64
	RatingDelta int
}

// Player holds a ladder entry.
type Player struct {
	Addr   address
	Rating int
	Wins   int
	Losses int
}

var (
	matches avl.Tree // zero-padded id -> *Match
	players avl.Tree // address -> *Player
	nextID  = 1
)

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func mustMatch(id int) *Match {
	v := matches.Get(idKey(id))
	ok := v != nil
	if !ok {
		panic("kifora: no match with id " + strconv.Itoa(id))
	}
	return v.(*Match)
}

func getPlayer(a address) *Player {
	v := players.Get(a.String())
	ok := v != nil
	if ok {
		return v.(*Player)
	}
	p := &Player{Addr: a, Rating: startRating}
	players.Set(a.String(), p)
	return p
}

// parseKomi turns "7.5" or "-0.5" into half points (15, -1).
func parseKomi(s string) int {
	s = strings.TrimSpace(s)
	if s == "" {
		return 15
	}
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i+1:]
	}
	n, err := strconv.Atoi(whole)
	if err != nil || (frac != "5" && frac != "") {
		panic(goban.ErrBadKomi.Error())
	}
	h := n * 2
	if frac == "5" {
		h++
	}
	if neg {
		h = -h
	}
	return h
}

// paidIn returns the ugnot attached to the current call. Coins can only
// be trusted when the call comes straight from a user transaction.
func paidIn(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("kifora: stakes must be sent directly from a user transaction")
	}
	for _, c := range sent {
		if c.Denom != denom {
			panic("kifora: only ugnot is accepted")
		}
	}
	return sent.AmountOf(denom)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

// Challenge opens a new match and returns its id.
//
//   - size: 9, 13 or 19
//   - komi: white's compensation, a half-point value such as "7.5" (default "7.5")
//   - color: "black", "white" or "random" — the creator's color
//   - opponent: optional address; when set only they may accept
//   - timeoutMinutes: time allowed per move (5 minutes to 7 days)
//
// Any ugnot sent with the call becomes the stake; the opponent must
// match it exactly and the winner takes both.
func Challenge(cur realm, size int, komi string, color string, opponent address, timeoutMinutes int) int {
	if !goban.ValidSize(size) {
		panic("kifora: board size must be 9, 13 or 19")
	}
	komiHalf := parseKomi(komi)
	color = strings.ToLower(strings.TrimSpace(color))
	if color == "" {
		color = "random"
	}
	if color != "black" && color != "white" && color != "random" {
		panic("kifora: color must be black, white or random")
	}
	if timeoutMinutes < minTimeoutMins || timeoutMinutes > maxTimeoutMins {
		panic("kifora: timeoutMinutes must be between 5 and 10080")
	}
	stake := paidIn(cur)
	if stake > maxStake {
		panic("kifora: stake too large")
	}
	caller := cur.Previous().Address()
	if opponent == caller {
		panic("kifora: you cannot challenge yourself")
	}
	if opponent != "" && !opponent.IsValid() {
		panic("kifora: invalid opponent address")
	}
	// Validate komi via the engine before storing anything.
	goban.NewGame(size, komiHalf)

	id := nextID
	nextID++
	m := &Match{
		ID:          id,
		Creator:     caller,
		Invitee:     opponent,
		ColorChoice: color,
		Size:        size,
		KomiHalf:    komiHalf,
		Stake:       stake,
		TimeoutSec:  int64(timeoutMinutes) * 60,
		Status:      Open,
		CreatedAt:   time.Now(),
	}
	matches.Set(idKey(id), m)
	return id
}

// Cancel withdraws an open challenge and refunds the creator's stake.
func Cancel(cur realm, id int) {
	m := mustMatch(id)
	caller := cur.Previous().Address()
	if m.Status != Open {
		panic("kifora: only open challenges can be cancelled")
	}
	if caller != m.Creator {
		panic("kifora: only the creator can cancel")
	}
	m.Status = Cancelled
	m.EndedAt = time.Now()
	pay(cur, m.Creator, m.Stake)
}

// Accept joins an open challenge, matching its stake exactly.
func Accept(cur realm, id int) {
	m := mustMatch(id)
	caller := cur.Previous().Address()
	if m.Status != Open {
		panic("kifora: challenge is not open")
	}
	if caller == m.Creator {
		panic("kifora: you cannot accept your own challenge")
	}
	if m.Invitee != "" && caller != m.Invitee {
		panic("kifora: this challenge is reserved for another player")
	}
	if paid := paidIn(cur); paid != m.Stake {
		panic("kifora: send exactly " + strconv.FormatInt(m.Stake, 10) + "ugnot to match the stake")
	}
	creatorBlack := m.ColorChoice == "black"
	if m.ColorChoice == "random" {
		// Deterministic coin flip from both addresses and the id. It is
		// public and predictable — fine for colors, never for money.
		h := uint32(2166136261)
		for _, c := range []byte(m.Creator.String() + caller.String() + strconv.Itoa(id)) {
			h ^= uint32(c)
			h *= 16777619
		}
		creatorBlack = h%2 == 0
	}
	if creatorBlack {
		m.Black, m.White = m.Creator, caller
	} else {
		m.Black, m.White = caller, m.Creator
	}
	m.Game = goban.NewGame(m.Size, m.KomiHalf)
	m.Status = Active
	now := time.Now()
	m.StartedAt = now
	m.LastMoveAt = now
}

func (m *Match) colorOf(a address) goban.Color {
	switch a {
	case m.Black:
		return goban.Black
	case m.White:
		return goban.White
	}
	return goban.Empty
}

func (m *Match) addrOf(c goban.Color) address {
	if c == goban.Black {
		return m.Black
	}
	return m.White
}

func activeSeat(cur realm, id int) (*Match, goban.Color) {
	m := mustMatch(id)
	if m.Status != Active {
		panic("kifora: match is not active")
	}
	c := m.colorOf(cur.Previous().Address())
	if c == goban.Empty {
		panic("kifora: you are not playing in this match")
	}
	return m, c
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Play places a stone, e.g. point "D4" (column letters skip I), or
// "pass". Illegal moves — occupied, suicide, ko — are rejected.
func Play(cur realm, id int, point string) {
	m, c := activeSeat(cur, id)
	if strings.EqualFold(strings.TrimSpace(point), "pass") {
		check(m.Game.Pass(c))
	} else {
		x, y, err := m.Game.Board.ParseCoord(point)
		check(err)
		_, err = m.Game.Play(c, x, y)
		check(err)
	}
	m.LastMoveAt = time.Now()
}

// Pass passes your turn. Two passes in a row start scoring.
func Pass(cur realm, id int) {
	m, c := activeSeat(cur, id)
	check(m.Game.Pass(c))
	m.LastMoveAt = time.Now()
}

// Resign concedes the match.
func Resign(cur realm, id int) {
	m, c := activeSeat(cur, id)
	check(m.Game.Resign(c))
	settle(cur, m)
}

// MarkDead toggles the dead/alive mark on the group at point during
// scoring. Any change clears both players' acceptance.
func MarkDead(cur realm, id int, point string) {
	m, _ := activeSeat(cur, id)
	x, y, err := m.Game.Board.ParseCoord(point)
	check(err)
	check(m.Game.ToggleDead(x, y))
	m.LastMoveAt = time.Now()
}

// AcceptScore agrees to the current dead-stone marking. When both
// players have accepted, the game is scored and the stake is paid.
func AcceptScore(cur realm, id int) {
	m, c := activeSeat(cur, id)
	done, err := m.Game.Accept(c)
	check(err)
	if done {
		settle(cur, m)
		return
	}
	m.LastMoveAt = time.Now()
}

// Resume returns to play when players disagree about dead stones.
func Resume(cur realm, id int) {
	m, _ := activeSeat(cur, id)
	check(m.Game.Resume())
	m.LastMoveAt = time.Now()
}

// Deadline returns when the current waiting period expires.
func (m *Match) Deadline() time.Time {
	return m.LastMoveAt.Add(time.Duration(m.TimeoutSec) * time.Second)
}

// ClaimTimeout ends a match whose opponent has run out of time.
//
// While playing, the player NOT on move may claim a win once the
// mover's time has expired. While scoring, a player who has accepted
// may finalise the count if the opponent stays silent past the deadline.
func ClaimTimeout(cur realm, id int) {
	m, c := activeSeat(cur, id)
	if !time.Now().After(m.Deadline()) {
		panic("kifora: the opponent still has time")
	}
	g := m.Game
	switch g.Phase {
	case goban.Playing:
		if g.ToMove == c {
			panic("kifora: it is your move — you cannot claim on your own clock")
		}
		check(g.Forfeit(c, "timeout"))
	case goban.Scoring:
		if !g.Accepted[c] {
			panic("kifora: accept the score first, then claim")
		}
		_, err := g.Accept(c.Opponent())
		check(err)
	}
	settle(cur, m)
}

// settle pays the pot to the winner and updates ratings.
func settle(cur realm, m *Match) {
	m.Status = Done
	m.EndedAt = time.Now()
	winC := m.Game.Winner
	winner := m.addrOf(winC)
	loser := m.addrOf(winC.Opponent())
	m.Winner = winner
	m.Payout = m.Stake * 2
	pay(cur, winner, m.Payout)

	w, l := getPlayer(winner), getPlayer(loser)
	d := eloDelta(w.Rating, l.Rating)
	w.Rating += d
	l.Rating -= d
	w.Wins++
	l.Losses++
	m.RatingDelta = d
}

// expectedPermille[i] = 1000 / (1 + 10^(-25i/400)).
var expectedPermille = []int{500, 536, 571, 606, 640, 673, 703, 733, 760, 785, 808, 830, 849, 867, 882, 896, 909, 920, 930, 939, 947, 954, 960, 965, 969, 973, 977, 980, 983, 985, 987, 989, 990}

// eloDelta returns the rating points the winner gains (and the loser loses).
func eloDelta(winner, loser int) int {
	diff := winner - loser
	neg := diff < 0
	if neg {
		diff = -diff
	}
	i := (diff + 12) / 25
	if i >= len(expectedPermille) {
		i = len(expectedPermille) - 1
	}
	e := expectedPermille[i] // expected score of the stronger player
	if neg {
		e = 1000 - e
	}
	d := (eloK*(1000-e) + 500) / 1000
	if d < 1 {
		d = 1
	}
	return d
}

// GetRating returns a player's ladder rating (1500 if unrated).
func GetRating(addr address) int {
	v := players.Get(addr.String())
	ok := v != nil
	if !ok {
		return startRating
	}
	return v.(*Player).Rating
}

// MatchCount returns how many matches have been created.
func MatchCount() int {
	return nextID - 1
}
