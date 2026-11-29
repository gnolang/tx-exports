package arena3

import (
	"chain/runtime"
	"strconv"
)

// Quick Match: a first-in-first-out queue. One tap, no address
// hunting. JoinQueue puts the caller in line; when a second player
// joins, the two are matched at once and a PvP battle starts, no
// accept step. The first player in line moves first. LeaveQueue steps
// out. The matched battle is a normal PvP battle: same turns, same
// damage and skill rules, winner +40 XP, loser -10 XP (floor 0,
// level never drops), 1 win per battle. The challenge flow
// (CreateChallenge and friends) stays as a second way to fight.
//
// Queueing needs a registered player with a deck set. A player cannot
// queue twice, and cannot queue while a PvP battle is already
// running for them.

var queue []address // waiting players, in join order

// JoinQueue enters the matchmaking queue. If someone is already
// waiting, the two are matched at once and the battle starts. The
// return is the battle id when matched, -1 while waiting.
func JoinQueue(cur realm) {
	runtime.AssertOriginCall()
	joinQueue(cur.Previous().Address())
}

func joinQueue(user address) int {
	ps := mustPlayer(user)
	if !ps.deckSet {
		panic("deck not set")
	}
	for _, q := range queue {
		if q == user {
			panic("already in queue")
		}
	}
	if hasActivePvPBattle(user) {
		panic("already in a pvp battle")
	}
	if len(queue) > 0 {
		foe := queue[0]
		queue = queue[1:]
		return startMatchedBattle(foe, user)
	}
	queue = append(queue, user)
	return -1
}

// LeaveQueue steps out of the matchmaking queue. Errors when the
// caller is not waiting.
func LeaveQueue(cur realm) {
	runtime.AssertOriginCall()
	leaveQueue(cur.Previous().Address())
}

func leaveQueue(user address) {
	for i, q := range queue {
		if q == user {
			queue = append(queue[:i], queue[i+1:]...)
			return
		}
	}
	panic("not in queue")
}

// startMatchedBattle opens a PvP battle between two queued players at
// once, with no accept step. The first player in line is the
// challenger and moves first. A challenge record with status
// "accepted" is kept so the battle shows up in the same challenge
// lists and renders as a challenged battle.
func startMatchedBattle(first, second address) int {
	id := nextChallenge
	nextChallenge++
	pvpChallenges.Set(strconv.Itoa(id), &pvpChallenge{id: id, challenger: first, opponent: second, status: "accepted"})
	startPvPBattle(id, first, second)
	return id
}

// hasActivePvPBattle is true when the player has a PvP battle still
// running, challenged or matched.
func hasActivePvPBattle(user address) bool {
	found := false
	pvpBattles.Iterate("", "", func(key string, value any) bool {
		pb := value.(*pvpBattle)
		if pb.status == "active" && (pb.challenger == user || pb.opponent == user) {
			found = true
		}
		return false
	})
	return found
}

// GetQueue returns the waiting players, in join order.
func GetQueue() []address {
	out := []address{}
	for _, q := range queue {
		out = append(out, q)
	}
	return out
}

// queuePosition is the 1-based spot in line, 0 when not waiting.
func queuePosition(user address) int {
	for i, q := range queue {
		if q == user {
			return i + 1
		}
	}
	return 0
}

// renderQueue renders the waiting line. "QUEUE empty" when nobody is
// waiting, else "QUEUE <addr> <addr> ..." in join order.
func renderQueue() string {
	if len(queue) == 0 {
		return "QUEUE empty\n"
	}
	out := "QUEUE"
	for _, q := range queue {
		out += " " + q.String()
	}
	return out + "\n"
}
