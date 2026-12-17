package latido

import "strconv"

type activity struct {
	Points  int64
	Count   int
	Streak  int
	LastDay int64
}

var proofs = make(map[string]Proof)
var proofIndex = make(map[int]string)
var userIndex = make(map[string]string)
var lastClaim = make(map[string]int64)
var activities = make(map[string]activity)

func utcDay(seconds int64) int64 {
	day := seconds / 86400
	if seconds%86400 < 0 {
		day--
	}
	return day
}

// The caller has already checked the attestation. IDs and account strings
// cannot contain ':'. The latest day also records historical membership.
func recordProof(p Proof) {
	if _, used := proofs[p.SessionHash]; used {
		panic("latido: session already claimed")
	}
	pair := p.User + ":" + p.ChallengeID
	if last, ok := lastClaim[pair]; ok && last >= p.Day {
		panic("latido: daily limit")
	}
	a := activities[p.User]
	if a.Count > 0 && p.Day < a.LastDay {
		panic("latido: earlier block day")
	}
	if a.Count == 0 || p.Day > a.LastDay+1 {
		a.Streak = 1
	} else if p.Day == a.LastDay+1 {
		a.Streak++
	}
	a.LastDay = p.Day
	a.Points += int64(p.Score)
	a.Count++
	p.Number = len(proofs) + 1
	if a.Points < 0 || a.Count <= 0 || p.Number <= 0 {
		panic("latido: counter overflow")
	}
	key := p.User + ":" + strconv.Itoa(a.Count)

	proofs[p.SessionHash] = p
	proofIndex[p.Number] = p.SessionHash
	userIndex[key] = p.SessionHash
	lastClaim[pair] = p.Day
	activities[p.User] = a
}

func HasProof(user, challengeID string) bool {
	if !validUser(user) || !validID(challengeID) {
		return false
	}
	_, ok := lastClaim[user+":"+challengeID]
	return ok
}

func PointsOf(user string) int64 {
	return activities[user].Points
}

func StreakOf(user string) int {
	a := activities[user]
	if a.LastDay < utcDay(blockTime())-1 {
		return 0
	}
	return a.Streak
}
