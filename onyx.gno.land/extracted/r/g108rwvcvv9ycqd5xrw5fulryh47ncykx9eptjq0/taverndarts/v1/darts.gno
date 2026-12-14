package taverndarts

import (
	"errors"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

var matches []*Match
var players []*Player
var randState uint64

// getMatch returns the match with the given id, or nil.
// Match ids start at 1 and match the slice position, so lookup is direct.
func getMatch(id int) *Match {
	if id < 1 || id > len(matches) {
		return nil
	}
	return matches[id-1]
}

// findPlayer returns the registered player for an address, or nil.
func findPlayer(addr address) *Player {
	for _, p := range players {
		if p.Addr == addr {
			return p
		}
	}
	return nil
}

// registerPlayer returns the player for an address, creating the record
// on first sight. The player list is capped so state cannot grow without bound.
func registerPlayer(addr address) (*Player, error) {
	if p := findPlayer(addr); p != nil {
		return p, nil
	}
	if len(players) >= MaxPlayers {
		return nil, errors.New("player list is full")
	}
	p := &Player{Addr: addr}
	players = append(players, p)
	return p, nil
}

// displayName returns a player's chosen name, or a shortened address.
func displayName(addr address) string {
	if p := findPlayer(addr); p != nil && p.Name != "" {
		return p.Name
	}
	return shortAddr(addr)
}

// shortAddr shortens an address for display. Addresses are bech32 ASCII,
// so slicing bytes is safe.
func shortAddr(addr address) string {
	s := addr.String()
	if len(s) > 12 {
		return s[:12] + "..."
	}
	return s
}

// nextRand advances the realm's deterministic PRNG (xorshift64) and returns
// the next value. The seed comes from the block time on first use, so every
// throw is reproducible from chain state and no throw can be predicted by a
// player before they commit to it.
func nextRand() uint64 {
	if randState == 0 {
		randState = uint64(time.Now().UnixNano())
		if randState == 0 {
			randState = 0x9E3779B97F4A7C15
		}
	}
	x := randState
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	randState = x
	return x
}

// hitChance is the chance (out of 100) of hitting the chosen target.
// Small numbers are easy, the bull is hard: every throw is a risk decision.
func hitChance(target int) int {
	switch {
	case target == BullTarget:
		return 40
	case target >= 16:
		return 60
	case target >= 11:
		return 70
	case target >= 6:
		return 80
	default:
		return 90
	}
}

// --- coin handling -------------------------------------------------------
//
// Stakes arrive as the send envelope of a direct user call
// (gnokey maketx call -send ...). unsafe.OriginSend() only describes coins
// that really landed at this realm when the caller is a pure EOA, so every
// coin-accepting entry point requires cur.Previous().IsUserCall(): an
// intermediate realm or a maketx run ephemeral realm could otherwise spend
// the envelope elsewhere and leave OriginSend describing a phantom payment
// that would drain stakes already escrowed here.
//
// The mirror-image trap: coins in the envelope are credited to the realm
// before the function runs, and a function that merely returns an error
// still commits the transaction. So any failure after coins may have been
// sent must panic (reverting the whole transaction, coins included), never
// return an error. Friendly entry points refuse coins outright for the
// same reason: sent coins would otherwise be trapped in the realm.

// sentStake reads the caller's stake. It reports whether any coins were
// sent and, if so, the ugnot amount. Malformed sends (wrong denom, more
// than one coin) panic so the coins revert to the sender.
func sentStake(cur realm) (amount int64, sent bool) {
	if !cur.Previous().IsUserCall() {
		return 0, false
	}
	coins := unsafe.OriginSend()
	if len(coins) == 0 {
		return 0, false
	}
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount <= 0 {
		panic("stake must be a single ugnot amount")
	}
	return coins[0].Amount, true
}

// requireStake reads a mandatory stake for a wager entry point, panicking
// (and so reverting the coins) on anything invalid.
func requireStake(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("wager matches must be created by a direct user call (maketx call -send)")
	}
	amount, sent := sentStake(cur)
	if !sent {
		panic("send your stake with the call, e.g. -send 1000000ugnot")
	}
	if amount > MaxStake {
		panic(ufmt.Sprintf("stake too large: max %dugnot per player", MaxStake))
	}
	return amount
}

// checkNoCoins refuses coins on entry points that take none, so nobody can
// trap funds in the realm by sending to the wrong function.
func checkNoCoins(cur realm) {
	if _, sent := sentStake(cur); sent {
		panic("do not send coins with this call")
	}
}

// pay sends ugnot from the realm's escrow to an address. SendCoins panics
// on failure, reverting the whole transaction, so a match can never be
// marked settled without the coins actually moving.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// newMatch registers the creator and appends an open match.
func newMatch(caller address, stake int64, invited address, rematchOf int) (*Match, error) {
	if len(matches) >= MaxMatches {
		return nil, errors.New("match list is full")
	}
	if _, err := registerPlayer(caller); err != nil {
		return nil, err
	}
	now := time.Now().Unix()
	m := &Match{
		ID:           len(matches) + 1,
		Player1:      caller,
		DartsLeft:    DartsPerTurn,
		Status:       StatusOpen,
		Stake:        stake,
		Invited:      invited,
		RematchOf:    rematchOf,
		CreatedAt:    now,
		LastActionAt: now,
	}
	matches = append(matches, m)
	chain.Emit("MatchCreated", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String(),
		"stake", ufmt.Sprintf("%d", stake), "rematchOf", ufmt.Sprintf("%d", rematchOf))
	return m, nil
}

// CreateMatch opens a friendly match. The caller is player 1 and waits for
// a challenger. Returns the match id. Send no coins; for a staked match
// use CreateWagerMatch.
func CreateMatch(cur realm) (int, error) {
	checkNoCoins(cur)
	caller := cur.Previous().Address()
	m, err := newMatch(caller, 0, "", 0)
	if err != nil {
		return 0, err
	}
	return m.ID, nil
}

// CreateWagerMatch opens a wager match, staking the ugnot sent with the
// call. The joiner must stake exactly the same amount; the winner takes
// the whole pot. The creator can cancel while the match is unjoined and
// reclaim the stake. Panics (reverting the stake) on any invalid call.
func CreateWagerMatch(cur realm) int {
	stake := requireStake(cur)
	caller := cur.Previous().Address()
	m, err := newMatch(caller, stake, "", 0)
	if err != nil {
		panic(err.Error())
	}
	return m.ID
}

// rematchOpponent validates a rematch request and returns the opponent.
func rematchOpponent(caller address, prevID int) (address, error) {
	prev := getMatch(prevID)
	if prev == nil {
		return "", errors.New("no such match")
	}
	if prev.Status != StatusFinished {
		return "", errors.New("rematch needs a finished match")
	}
	if caller == prev.Player1 {
		return prev.Player2, nil
	}
	if caller == prev.Player2 {
		return prev.Player1, nil
	}
	return "", errors.New("only the two players can call a rematch")
}

// CreateRematch opens a friendly rematch of a finished match. Only the
// other player from that match may join the new one.
func CreateRematch(cur realm, prevID int) (int, error) {
	checkNoCoins(cur)
	caller := cur.Previous().Address()
	opponent, err := rematchOpponent(caller, prevID)
	if err != nil {
		return 0, err
	}
	m, err := newMatch(caller, 0, opponent, prevID)
	if err != nil {
		return 0, err
	}
	return m.ID, nil
}

// CreateWagerRematch is CreateRematch with a stake sent with the call;
// the invited opponent must match it to join.
func CreateWagerRematch(cur realm, prevID int) int {
	stake := requireStake(cur)
	caller := cur.Previous().Address()
	opponent, err := rematchOpponent(caller, prevID)
	if err != nil {
		panic(err.Error())
	}
	m, err := newMatch(caller, stake, opponent, prevID)
	if err != nil {
		panic(err.Error())
	}
	return m.ID
}

// JoinMatch takes the open seat in a match. The poster cannot play against
// themself, a rematch seat is reserved for the invited opponent, and a
// wager match requires staking exactly the creator's stake (sent with the
// call). Failures panic when coins were sent, so a refused join never
// traps the would-be stake in the realm.
func JoinMatch(cur realm, id int) error {
	caller := cur.Previous().Address()
	amount, sent := sentStake(cur)
	fail := func(msg string) error {
		if sent {
			panic(msg)
		}
		return errors.New(msg)
	}
	m := getMatch(id)
	if m == nil {
		return fail("no such match")
	}
	if m.Status != StatusOpen {
		return fail("match is not open")
	}
	if caller == m.Player1 {
		return fail("cannot play against yourself")
	}
	if len(m.Invited) != 0 && caller != m.Invited {
		return fail("this seat is reserved for the rematch opponent")
	}
	if m.Stake > 0 {
		if !cur.Previous().IsUserCall() {
			panic("wager matches must be joined by a direct user call (maketx call -send)")
		}
		if !sent || amount != m.Stake {
			panic(ufmt.Sprintf("wager match: send exactly %dugnot to join", m.Stake))
		}
	} else if sent {
		panic("friendly match: do not send coins")
	}
	if _, err := registerPlayer(caller); err != nil {
		return fail(err.Error())
	}
	m.Player2 = caller
	m.Status = StatusActive
	m.LastActionAt = time.Now().Unix()
	chain.Emit("MatchJoined", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String(),
		"stake", ufmt.Sprintf("%d", m.Stake))
	return nil
}

// CancelMatch cancels an open (unjoined) match. Only the creator can
// cancel, and their stake, if any, is refunded in full.
func CancelMatch(cur realm, id int) error {
	checkNoCoins(cur)
	caller := cur.Previous().Address()
	m := getMatch(id)
	if m == nil {
		return errors.New("no such match")
	}
	if m.Status != StatusOpen {
		return errors.New("only an open match can be cancelled")
	}
	if caller != m.Player1 {
		return errors.New("only the creator can cancel")
	}
	m.Status = StatusCancelled
	if m.Stake > 0 && !m.Settled {
		m.Settled = true
		pay(cur, m.Player1, m.Stake)
		chain.Emit("StakeRefunded", "match", ufmt.Sprintf("%d", m.ID), "player", m.Player1.String(),
			"amount", ufmt.Sprintf("%d", m.Stake))
	}
	chain.Emit("MatchCancelled", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String())
	return nil
}

// ClaimStalledRefund cancels a match that has sat untouched for
// StallTimeoutSeconds (open and unjoined, or active with no throw) and
// refunds every stake to its owner. Anyone may trigger it: the refund
// destinations are fixed, so the caller cannot divert anything. This is
// the escape hatch if an opponent walks away mid-match.
func ClaimStalledRefund(cur realm, id int) error {
	checkNoCoins(cur)
	m := getMatch(id)
	if m == nil {
		return errors.New("no such match")
	}
	now := time.Now().Unix()
	switch m.Status {
	case StatusOpen:
		if now-m.CreatedAt < StallTimeoutSeconds {
			return errors.New("match is not stalled yet")
		}
	case StatusActive:
		if now-m.LastActionAt < StallTimeoutSeconds {
			return errors.New("match is not stalled yet")
		}
	default:
		return errors.New("match is already over")
	}
	wasActive := m.Status == StatusActive
	m.Status = StatusCancelled
	if m.Stake > 0 && !m.Settled {
		m.Settled = true
		pay(cur, m.Player1, m.Stake)
		chain.Emit("StakeRefunded", "match", ufmt.Sprintf("%d", m.ID), "player", m.Player1.String(),
			"amount", ufmt.Sprintf("%d", m.Stake))
		if wasActive {
			pay(cur, m.Player2, m.Stake)
			chain.Emit("StakeRefunded", "match", ufmt.Sprintf("%d", m.ID), "player", m.Player2.String(),
				"amount", ufmt.Sprintf("%d", m.Stake))
		}
	}
	chain.Emit("MatchCancelled", "match", ufmt.Sprintf("%d", m.ID), "player", cur.Previous().Address().String())
	return nil
}

// ThrowDart throws one dart at a target number (1-20) or the bull (25).
// A hit scores the target's points, a miss scores nothing. Three darts make
// a turn, then play passes to the other player. The first player to reach
// WinScore wins the match immediately and, in a wager match, is paid the
// whole pot in the same transaction.
func ThrowDart(cur realm, id int, target int) (int, error) {
	checkNoCoins(cur)
	caller := cur.Previous().Address()
	m := getMatch(id)
	if m == nil {
		return 0, errors.New("no such match")
	}
	if m.Status != StatusActive {
		return 0, errors.New("match is not active")
	}
	if target < 1 || (target > 20 && target != BullTarget) {
		return 0, errors.New("target must be 1-20 or 25 (bull)")
	}
	var myScore *int
	if caller == m.Player1 && m.Turn == 0 {
		myScore = &m.Score1
	} else if caller == m.Player2 && m.Turn == 1 {
		myScore = &m.Score2
	} else {
		return 0, errors.New("not your turn")
	}

	points := 0
	if int(nextRand()%100) < hitChance(target) {
		points = target
	}
	*myScore += points
	m.Throws++
	m.DartsLeft--
	m.LastActionAt = time.Now().Unix()
	if len(m.History) < MaxHistory {
		m.History = append(m.History, Throw{
			Player: caller, Target: target, Points: points,
			Score1: m.Score1, Score2: m.Score2,
		})
	}
	chain.Emit("DartThrown", "match", ufmt.Sprintf("%d", m.ID), "player", caller.String(), "target", ufmt.Sprintf("%d", target), "points", ufmt.Sprintf("%d", points))

	p := findPlayer(caller)
	if p != nil {
		p.Points += points
		if target == BullTarget && points == BullTarget {
			p.Bullseyes++
		}
	}

	if *myScore >= WinScore {
		m.Status = StatusFinished
		m.Winner = caller
		loser := m.Player1
		if caller == m.Player1 {
			loser = m.Player2
		}
		if p1 := findPlayer(m.Player1); p1 != nil {
			p1.Played++
			if m.Score1 > p1.BestScore {
				p1.BestScore = m.Score1
			}
		}
		if p2 := findPlayer(m.Player2); p2 != nil {
			p2.Played++
			if m.Score2 > p2.BestScore {
				p2.BestScore = m.Score2
			}
		}
		if w := findPlayer(caller); w != nil {
			w.Wins++
			w.Streak++
			if w.Streak > w.BestStreak {
				w.BestStreak = w.Streak
			}
		}
		if l := findPlayer(loser); l != nil {
			l.Streak = 0
		}
		chain.Emit("MatchWon", "match", ufmt.Sprintf("%d", m.ID), "winner", caller.String(), "score", ufmt.Sprintf("%d", *myScore))
		if m.Stake > 0 && !m.Settled {
			m.Settled = true
			pot := 2 * m.Stake
			if w := findPlayer(caller); w != nil {
				w.PotWon += pot
			}
			pay(cur, caller, pot)
			chain.Emit("PotPaid", "match", ufmt.Sprintf("%d", m.ID), "winner", caller.String(),
				"amount", ufmt.Sprintf("%d", pot))
		}
		return points, nil
	}

	if m.DartsLeft == 0 {
		m.Turn = 1 - m.Turn
		m.DartsLeft = DartsPerTurn
	}
	return points, nil
}

// SetName sets the caller's display name, shown on the board instead of
// their address. Names are 1-32 characters from a safe set; anything else is
// refused at write time so the board can never be broken by a name.
func SetName(cur realm, name string) error {
	checkNoCoins(cur)
	caller := cur.Previous().Address()
	if len(name) < 1 || len(name) > MaxNameLen {
		return errors.New("name must be 1-32 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !ok {
			return errors.New("name may only use letters, digits, space, - and _")
		}
	}
	p, err := registerPlayer(caller)
	if err != nil {
		return err
	}
	p.Name = name
	return nil
}

// MatchCount returns how many matches exist.
func MatchCount() int {
	return len(matches)
}

// PlayerCount returns how many players are registered.
func PlayerCount() int {
	return len(players)
}

// better orders leaderboard rows: more wins first, then more points,
// then the smaller address so the order is always deterministic.
func better(a, b *Player) bool {
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	return a.Addr.String() < b.Addr.String()
}

// topPlayers returns the best n players by wins, then points.
func topPlayers(n int) []*Player {
	list := make([]*Player, len(players))
	copy(list, players)
	for i := 0; i < len(list); i++ {
		best := i
		for j := i + 1; j < len(list); j++ {
			if better(list[j], list[best]) {
				best = j
			}
		}
		list[i], list[best] = list[best], list[i]
	}
	if len(list) > n {
		list = list[:n]
	}
	return list
}

// headToHead counts finished matches between two players:
// wins for a, wins for b.
func headToHead(a, b address) (int, int) {
	wa, wb := 0, 0
	for _, m := range matches {
		if m.Status != StatusFinished {
			continue
		}
		if (m.Player1 == a && m.Player2 == b) || (m.Player1 == b && m.Player2 == a) {
			if m.Winner == a {
				wa++
			} else {
				wb++
			}
		}
	}
	return wa, wb
}
