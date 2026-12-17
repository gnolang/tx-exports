package latido

import "strconv"

const pageMax = 50

func ChallengeByID(id string) (Challenge, bool) {
	c, ok := challenges[id]
	return c, ok
}

func ProofByHash(hash string) (Proof, bool) {
	p, ok := proofs[hash]
	return p, ok
}

func ChallengeCount() int          { return len(challenges) }
func ProofCount() int              { return len(proofs) }
func ProofCountOf(user string) int { return activities[user].Count }

// Offsets are zero-based. Bound by subtraction before adding to avoid
// overflow on untrusted pagination inputs.
func pageSize(total, offset, limit int) int {
	if offset < 0 || offset >= total || limit <= 0 {
		return 0
	}
	if limit > pageMax {
		limit = pageMax
	}
	if limit > total-offset {
		return total - offset
	}
	return limit
}

func Challenges(offset, limit int) []Challenge {
	n := pageSize(ChallengeCount(), offset, limit)
	page := make([]Challenge, n)
	for i := 0; i < n; i++ {
		page[i] = challenges[challengeIndex[offset+i+1]]
	}
	return page
}

func History(offset, limit int) []Proof {
	n := pageSize(ProofCount(), offset, limit)
	page := make([]Proof, n)
	for i := 0; i < n; i++ {
		page[i] = proofs[proofIndex[offset+i+1]]
	}
	return page
}

func HistoryOf(user string, offset, limit int) []Proof {
	n := pageSize(ProofCountOf(user), offset, limit)
	page := make([]Proof, n)
	for i := 0; i < n; i++ {
		key := user + ":" + strconv.Itoa(offset+i+1)
		page[i] = proofs[userIndex[key]]
	}
	return page
}
