package latido

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1nj5veq4vlmmmzr6zd9w424n6stkvupjsxclrg4/pulseattest"
)

// Proof contains only public acceptance data. Day is the UTC Unix day
// of the block, not the date of the underlying workout.
type Proof struct {
	Number      int
	User        string
	ChallengeID string
	SessionHash string
	Score       int
	Day         int64
}

func validHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// Syntax only. Account identity comes exclusively from the VM.
func validUser(s string) bool {
	if len(s) != 40 || s[:2] != "g1" {
		return false
	}
	for _, r := range s[2:] {
		if !(r == '0' || r >= '2' && r <= '9' || r == 'a' ||
			r >= 'c' && r <= 'h' || r >= 'j' && r <= 'n' || r >= 'p' && r <= 'z') {
			return false
		}
	}
	return true
}

func validSegment(s string, max int, uppercase bool) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || uppercase && c >= 'A' && c <= 'Z' {
			continue
		}
		if i == 0 || !(c == '-' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}

func validDomain(network, path string) bool {
	if !validSegment(network, 48, true) || !strings.Contains(path, "/") {
		return false
	}
	for _, part := range strings.Split(path, "/") {
		if !validSegment(part, 64, false) {
			return false
		}
	}
	return true
}

// SubmitProof accepts only direct MsgCall. Never trust identity or the
// signature domain supplied by a relay.
func SubmitProof(cur realm, challengeID, sessionHash string, score int, expires int64, signature string) {
	runtime.AssertOriginCall()
	user := cur.Previous().Address().String()
	now := blockTime()
	p := Proof{User: user, ChallengeID: challengeID, SessionHash: sessionHash, Score: score, Day: utcDay(now)}
	verifyProof(p, chainID(), cur.PkgPath(), now, expires, signature)
	recordProof(p)
	chain.Emit("ProofAccepted", "user", user, "challengeID", challengeID,
		"sessionHash", sessionHash, "score", strconv.Itoa(score), "day", strconv.FormatInt(p.Day, 10))
}

func verifyProof(p Proof, network, path string, now, expires int64, signature string) {
	if !validUser(p.User) || !validDomain(network, path) {
		panic("latido: invalid context")
	}
	if !validID(p.ChallengeID) {
		panic("latido: invalid challenge")
	}
	c, exists := challenges[p.ChallengeID]
	if !exists {
		panic("latido: unknown challenge")
	}
	if !c.Active {
		panic("latido: inactive challenge")
	}
	if c.Expires <= now {
		panic("latido: challenge expired")
	}
	if p.Score < 70 || p.Score > 100 {
		panic("latido: invalid score")
	}
	if !validHash(p.SessionHash) {
		panic("latido: invalid session hash")
	}
	if expires <= 0 || expires <= now {
		panic("latido: attestation expired")
	}
	if len(oracleKey) == 0 {
		panic("latido: oracle not configured")
	}
	msg := pulseattest.Message(network, path, p.ChallengeID, p.User, p.SessionHash, p.Score, expires)
	if !pulseattest.Verify(oracleKey, msg, signature) {
		panic("latido: invalid signature")
	}
}
