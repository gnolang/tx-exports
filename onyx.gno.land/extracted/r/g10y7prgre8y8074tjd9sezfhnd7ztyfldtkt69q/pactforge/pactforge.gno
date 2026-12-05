// PactForge - on-chain commitments, verifiable badges, and puzzle treasure.
// Modules share one user profile and one penalty pool.
package pactforge

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"
)

// ---------------- constants ----------------

const (
	minStake  int64 = 1000000 // 1 GNOT (ugnot)
	minReward int64 = 1000000 // 1 GNOT
)

// ---------------- shared state ----------------

type Profile struct {
	Address        string
	CompletedCount int
	PuzzleCount    int
	Badges         string
}

var (
	profiles    = map[string]*Profile{}
	commitments = map[int]*Commitment{}
	puzzles     = map[int]*Puzzle{}
	pool        int64 // ugnot forfeited from failed commitments
	nextCommit  = 1
	nextPuzzle  = 1
)

func getProfile(addr string) *Profile {
	p := profiles[addr]
	if p == nil {
		p = &Profile{Address: addr, Badges: ""}
		profiles[addr] = p
	}
	return p
}

func hasBadge(p *Profile, name string) bool {
	for _, b := range strings.Split(p.Badges, ",") {
		if b == name {
			return true
		}
	}
	return false
}

func addBadge(p *Profile, name string) {
	if hasBadge(p, name) {
		return
	}
	if p.Badges == "" {
		p.Badges = name
	} else {
		p.Badges += "," + name
	}
}

func awardBadges(p *Profile) {
	if p.CompletedCount >= 1 {
		addBadge(p, "first_step")
	}
	if p.CompletedCount >= 3 {
		addBadge(p, "keeper")
	}
	if p.CompletedCount >= 10 {
		addBadge(p, "legend")
	}
	if p.PuzzleCount >= 1 {
		addBadge(p, "solver")
	}
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func validAddress(a address) bool {
	return a != "" && a.String() != ""
}

// ---------------- module 1: commitments ----------------

type Commitment struct {
	ID       int
	Owner    address
	Verifier address
	Goal     string
	Stake    int64
	Deadline int64
	Status   string // active | success | failed
}

// CreateCommitment stakes ugnot on a goal. Send coins with the tx.
func CreateCommitment(cur realm, goal string, verifier address, deadline int64) int {
	require(cur.Previous().IsUserCall(), "only direct user call")
	caller := cur.Previous().Address()
	require(len(goal) > 0 && len(goal) <= 200, "goal length invalid")
	require(deadline > time.Now().Unix(), "deadline in past")
	require(deadline < time.Now().Unix()+31536000, "deadline too far")
	require(verifier != caller, "verifier cannot be self")
	require(validAddress(verifier), "invalid verifier")

	stake := unsafe.OriginSend().AmountOf("ugnot")
	require(stake >= minStake, "stake too low")

	id := nextCommit
	nextCommit++
	commitments[id] = &Commitment{
		ID: id, Owner: caller, Verifier: verifier, Goal: goal,
		Stake: stake, Deadline: deadline, Status: "active",
	}
	return id
}

// VerifyCommitment: only the designated verifier, only after deadline.
func VerifyCommitment(cur realm, id int, success bool) {
	c := commitments[id]
	require(c != nil, "commitment not found")
	require(cur.Previous().IsUserCall(), "only direct user call")
	require(cur.Previous().Address() == c.Verifier, "only verifier")
	require(c.Status == "active", "not active")
	require(time.Now().Unix() >= c.Deadline, "deadline not reached")

	// Send before state change; SendCoins panics on failure, so a failed
	// transfer rolls back the whole tx including the status mutation below.
	if success {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), c.Owner, chain.NewCoins(chain.NewCoin("ugnot", c.Stake)))
		mutateCommitmentSuccess(id)
	} else {
		mutateCommitmentFail(id, c.Stake)
	}
}

// Kept as helpers so the state transitions are explicit.
func mutateCommitmentSuccess(id int) {
	c := commitments[id]
	c.Status = "success"
	p := getProfile(c.Owner.String())
	p.CompletedCount++
	awardBadges(p)
}

func mutateCommitmentFail(id int, stake int64) {
	c := commitments[id]
	c.Status = "failed"
	pool += stake
}

// ---------------- module 2: badges ----------------

func GetBadges(addr address) string {
	p := profiles[addr.String()]
	if p == nil {
		return "[]"
	}
	if p.Badges == "" {
		return "[]"
	}
	return "[" + p.Badges + "]"
}

// ---------------- module 3: puzzle treasure (commit-reveal) ----------------

type Puzzle struct {
	ID         int
	Creator    address
	Question   string
	AnswerHash [32]byte // sha256(answer)
	Reward     int64    // remaining ugnot
	MaxWinners int
	Winners    []string
	RevealAt   int64 // unix time when reveal phase opens
	Commits    map[string][32]byte // caller -> sha256(answer + salt)
	Revealed   map[string]bool
}

// CreatePuzzle funds a prize. answerHash = sha256(answer) computed off-chain.
// revealDelay seconds after creation, reveal phase opens.
func CreatePuzzle(cur realm, question string, answerHash [32]byte, maxWinners int, revealDelay int64) int {
	require(cur.Previous().IsUserCall(), "only direct user call")
	caller := cur.Previous().Address()
	require(len(question) > 0 && len(question) <= 300, "question length invalid")
	require(maxWinners > 0 && maxWinners <= 100, "maxWinners invalid")
	require(revealDelay >= 0 && revealDelay <= 86400, "revealDelay invalid")
	reward := unsafe.OriginSend().AmountOf("ugnot")
	require(reward >= int64(maxWinners)*minReward, "reward too low")

	id := nextPuzzle
	nextPuzzle++
	puzzles[id] = &Puzzle{
		ID: id, Creator: caller, Question: question,
		AnswerHash: answerHash, Reward: reward,
		MaxWinners: maxWinners, Winners: []string{},
		RevealAt: time.Now().Unix() + revealDelay,
		Commits:  map[string][32]byte{},
		Revealed: map[string]bool{},
	}
	return id
}

// CommitAnswer hides the answer during the commit phase.
// digest = sha256(answer + salt), computed off-chain.
func CommitAnswer(cur realm, id int, digest [32]byte) {
	require(cur.Previous().IsUserCall(), "only direct user call")
	p := puzzles[id]
	require(p != nil, "puzzle not found")
	require(time.Now().Unix() < p.RevealAt, "commit phase over")
	caller := cur.Previous().Address().String()
	require(len(p.Winners) < p.MaxWinners, "already solved")
	_, exists := p.Commits[caller]
	require(!exists, "already committed")
	p.Commits[caller] = digest
}

// RevealAnswer verifies both the commit and the answer, then pays out.
func RevealAnswer(cur realm, id int, answer string, salt string) bool {
	require(cur.Previous().IsUserCall(), "only direct user call")
	p := puzzles[id]
	require(p != nil, "puzzle not found")
	require(time.Now().Unix() >= p.RevealAt, "reveal not open")
	require(len(p.Winners) < p.MaxWinners, "already solved")

	caller := cur.Previous().Address().String()
	digest, ok := p.Commits[caller]
	require(ok, "no commit from caller")
	require(!p.Revealed[caller], "already revealed")

	if !verifyReveal(answer, salt, digest, p.AnswerHash) {
		return false
	}

	p.Revealed[caller] = true
	for _, w := range p.Winners {
		require(w != caller, "already claimed")
	}
	p.Winners = append(p.Winners, caller)

	// Split remaining reward among remaining slots: no leftovers.
	remaining := p.MaxWinners - len(p.Winners) + 1
	share := p.Reward / int64(remaining)
	if remaining == 1 {
		share = p.Reward
	}
	p.Reward -= share

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), cur.Previous().Address(), chain.NewCoins(chain.NewCoin("ugnot", share)))

	profile := getProfile(caller)
	profile.PuzzleCount++
	awardBadges(profile)
	return true
}

// Pure verifier: commit must match answer+salt AND answer must match puzzle hash.
func verifyReveal(answer string, salt string, digest [32]byte, answerHash [32]byte) bool {
	if sha256.Sum256([]byte(answer+salt)) != digest {
		return false
	}
	return sha256.Sum256([]byte(answer)) == answerHash
}

// FundPuzzleFromPool reuses forfeited stakes as puzzle rewards.
func FundPuzzleFromPool(cur realm, id int, amount int64) {
	require(cur.Previous().IsUserCall(), "only direct user call")
	p := puzzles[id]
	require(p != nil, "puzzle not found")
	require(amount > 0 && amount <= pool, "invalid amount")
	pool -= amount
	p.Reward += amount
}

// ---------------- render ----------------

func Render(path string) string {
	out := "# PactForge\n\nCommitments, badges and puzzle treasure on-chain.\n\n## Commitments\n"
	for i := 1; i < nextCommit; i++ {
		c := commitments[i]
		if c != nil && c.Status == "active" {
			out += "- #" + strconv.Itoa(i) + " " + c.Goal + " | " +
				strconv.FormatInt(c.Stake, 10) + "ugnot | deadline " +
				strconv.FormatInt(c.Deadline, 10) + "\n"
		}
	}
	out += "\n## Puzzles\n"
	for i := 1; i < nextPuzzle; i++ {
		p := puzzles[i]
		if p != nil {
			out += "- #" + strconv.Itoa(i) + " " + p.Question + " | " +
				strconv.Itoa(len(p.Winners)) + "/" + strconv.Itoa(p.MaxWinners) +
				" solved | reward " + strconv.FormatInt(p.Reward, 10) + "ugnot\n"
		}
	}
	out += "\nPenalty pool: " + strconv.FormatInt(pool, 10) + "ugnot\n"
	return out
}

func Now() int64 { return time.Now().Unix() }
