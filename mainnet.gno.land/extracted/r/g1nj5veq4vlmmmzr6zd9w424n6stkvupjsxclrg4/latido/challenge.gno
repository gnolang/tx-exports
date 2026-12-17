package latido

import "chain/runtime"

func validID(id string) bool {
	if len(id) == 0 || len(id) > 32 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || i > 0 && c == '-') {
			return false
		}
	}
	return true
}

func CreateChallenge(cur realm, id, name string, expires int64) {
	runtime.AssertOriginCall()
	requireAdmin(cur.Previous().Address())
	createChallenge(id, name, expires)
}

func createChallenge(id, name string, expires int64) {
	if !validID(id) || name == "" {
		panic("latido: invalid challenge")
	}
	if _, exists := challenges[id]; exists {
		panic("latido: duplicate challenge")
	}
	now := blockTime()
	if expires <= now {
		panic("latido: expiration must be in the future")
	}
	challenges[id] = Challenge{id, name, true, expires, now}
	challengeIndex[len(challenges)] = id
}

// SetChallengeActive changes the flag only. It never extends expiry.
func SetChallengeActive(cur realm, id string, active bool) {
	runtime.AssertOriginCall()
	requireAdmin(cur.Previous().Address())
	setChallengeActive(id, active)
}

func setChallengeActive(id string, active bool) {
	c, exists := challenges[id]
	if !exists {
		panic("latido: unknown challenge")
	}
	if active && c.Expires <= blockTime() {
		panic("latido: challenge expired")
	}
	c.Active = active
	challenges[id] = c
}
