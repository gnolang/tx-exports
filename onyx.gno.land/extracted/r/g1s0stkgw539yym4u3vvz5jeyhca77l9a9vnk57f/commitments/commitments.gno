// SPDX-License-Identifier: MIT

// Package commitments is a testnet commitment-deposit pool.
//
// A pool is opened once, with a goal id, a deadline, and a required number of
// proof days. People join by locking the realm's own test GRC20 (symbol
// UPLIFT, 6 decimals). A designated verifier records one verdict hash per
// person per day. Recording a day twice aborts, so a miss cannot be rewritten
// as a pass.
//
// After the deadline anyone may settle. Settle does not move tokens. It writes
// a claim for each person. Finishers later claim their own deposit back plus a
// pro-rata share of 96 percent of the deposits from people who did not finish.
// 4 percent of those missed deposits, plus integer-division dust, goes to the
// treasury. If nobody finished, each person can claim 96 percent of their own
// deposit and the treasury receives the rest. Each person calls Claim for
// themselves, and ClaimTreasury sends to the treasury address, never the caller.
// Render is the public scoreboard. Preview reads the same settlement math.
package commitments

import (
	"chain"
	"math"
	"strconv"
	"time"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	TokenName     = "Uplift Deposit"
	TokenSymbol   = "UPLIFT"
	TokenDecimals = 6

	// FinisherShareBps is the share of missed deposits that finishers split.
	// ProtocolShareBps is the share that accrues to the treasury. Together
	// they are Bps (100 percent).
	FinisherShareBps = 9_600
	ProtocolShareBps = 400
	Bps              = 10_000

	MaxProofDays    = 366
	MaxParticipants = 64

	// MaxMint is the largest faucet mint in one call: 1,000,000 tokens.
	MaxMint int64 = 1_000_000_000_000

	// maxPoolTotal keeps amount * Bps inside int64. Settlement uses mulDiv,
	// which is wider, but the cap also bounds storage of a single pool.
	maxPoolTotal int64 = math.MaxInt64 / Bps

	maxInt64 int64 = math.MaxInt64

	maxGoalLen    = 64
	maxVerdictLen = 128
)

// Pool is one shared goal.
type Pool struct {
	deadline          int64
	requiredProofDays int
	totalDeposited    int64
	opened            bool
	settled           bool
	missedTotal       int64
	finisherCount     int
	treasuryAccrued   int64
	treasuryClaimed   bool
	nobodyFinished    bool
}

// Commitment is one person's deposit and proof tally.
type Commitment struct {
	amount         int64
	proofsPassed   int
	proofsRecorded int
	joined         bool
	claimed        bool
}

var (
	ready    bool
	admin    address
	treasury address
	verifier address
	escrow   address
	selfPath string
	tokenKey string

	token  *grc20.Token
	ledger *grc20.PrivateLedger

	pools          = map[string]*Pool{}
	commitments    = map[string]map[address]*Commitment{}
	claimable      = map[string]map[address]int64{}
	participants   = map[string][]address{}
	proofRecorded  = map[string]map[address]map[int]bool{}
	proofPassedBit = map[string]map[address]map[int]bool{}
	verdictHashes  = map[string]map[address]map[int]string{}
	poolOrder      []string
)

// Init creates the test GRC20, registers it, and fixes the treasury and the
// verifier. The caller becomes the admin. A second call aborts.
func Init(cur realm, treasuryAddr, verifierAddr address) {
	if ready {
		panic("already ready")
	}
	caller := callerOf(cur)
	if !treasuryAddr.IsValid() || !verifierAddr.IsValid() {
		panic("invalid address")
	}
	if treasuryAddr == cur.Address() {
		panic("invalid address")
	}

	tok, led := grc20.NewToken(TokenName, TokenSymbol, TokenDecimals, 0, cur)
	key := grc20reg.Register(cross(cur), tok, "")

	token = tok
	ledger = led
	tokenKey = key
	admin = caller
	treasury = treasuryAddr
	verifier = verifierAddr
	escrow = cur.Address()
	selfPath = cur.PkgPath()
	ready = true

	chain.Emit(
		"Initialized",
		"admin", admin.String(),
		"treasury", treasury.String(),
		"verifier", verifier.String(),
		"escrow", escrow.String(),
		"token_key", tokenKey,
	)
}

// SetVerifier replaces the address allowed to record proofs. Admin only.
func SetVerifier(cur realm, next address) {
	mustReady()
	mustAdmin(cur)
	if !next.IsValid() {
		panic("invalid address")
	}
	verifier = next
	chain.Emit("VerifierSet", "verifier", next.String())
}

// OpenPool fixes the deadline and the required proof days for a goal id.
// The first caller sets the terms. Days recorded later are numbered
// 0 .. requiredProofDays-1.
func OpenPool(cur realm, goalID string, deadline int64, requiredProofDays int) {
	mustReady()
	if !validGoal(goalID) {
		panic("invalid goal")
	}
	if requiredProofDays <= 0 {
		panic("zero days")
	}
	if requiredProofDays > MaxProofDays {
		panic("too many days")
	}
	if deadline <= time.Now().Unix() {
		panic("deadline in the past")
	}
	if pools[goalID] != nil {
		panic("pool exists")
	}

	pools[goalID] = &Pool{
		deadline:          deadline,
		requiredProofDays: requiredProofDays,
		opened:            true,
	}
	poolOrder = append(poolOrder, goalID)
	chain.Emit(
		"PoolOpened",
		"goal_id", goalID,
		"opener", callerOf(cur).String(),
		"deadline", strconv.FormatInt(deadline, 10),
		"required_proof_days", strconv.Itoa(requiredProofDays),
	)
}

// CreateCommitment pulls amount of the test deposit into an open pool.
// deadline must equal the deadline stored at OpenPool. One address joins a
// pool once. The pool holds at most MaxParticipants deposits.
func CreateCommitment(cur realm, goalID string, amount int64, deadline int64) {
	mustReady()
	pool := poolMust(goalID)
	if pool.settled || time.Now().Unix() >= pool.deadline {
		panic("pool closed")
	}
	if deadline != pool.deadline {
		panic("terms mismatch")
	}
	if amount <= 0 {
		panic("zero amount")
	}
	if amount > maxPoolTotal || pool.totalDeposited > maxPoolTotal-amount {
		panic("amount too large")
	}
	user := callerOf(cur)
	bucket := commitmentBucket(goalID)
	if bucket[user] != nil && bucket[user].joined {
		panic("already joined")
	}
	if len(participants[goalID]) >= MaxParticipants {
		panic("pool full")
	}

	// Pull first. A panic from the token aborts the transaction on chain.
	// Doing it before the local writes also keeps a revived test panic from
	// recording a join that never moved tokens.
	pullFrom(cur, user, amount)

	bucket[user] = &Commitment{
		amount: amount,
		joined: true,
	}
	pool.totalDeposited += amount
	participants[goalID] = append(participants[goalID], user)

	chain.Emit(
		"CommitmentCreated",
		"goal_id", goalID,
		"user", user.String(),
		"amount", strconv.FormatInt(amount, 10),
		"deadline", strconv.FormatInt(deadline, 10),
	)
}

// RecordProof stores one verdict hash for one person on one day.
// Only the verifier may call it. The same day cannot be recorded twice,
// whether the first verdict passed or not. Proofs are accepted until
// settlement, including after the deadline.
func RecordProof(cur realm, goalID string, user address, day int, verdictHash string, passed bool) {
	mustReady()
	if callerOf(cur) != verifier {
		panic("not verifier")
	}
	pool := poolMust(goalID)
	if pool.settled {
		panic("already settled")
	}
	commitment := commitmentOf(goalID, user)
	if commitment == nil || !commitment.joined {
		panic("unknown commitment")
	}
	if day < 0 || day >= pool.requiredProofDays {
		panic("day out of range")
	}
	if !validVerdict(verdictHash) {
		panic("invalid verdict")
	}
	if proofSeen(goalID, user, day) {
		panic("duplicate proof")
	}

	setProof(goalID, user, day, verdictHash, passed)
	commitment.proofsRecorded++
	if passed {
		commitment.proofsPassed++
	}
	chain.Emit(
		"ProofRecorded",
		"goal_id", goalID,
		"user", user.String(),
		"day", strconv.Itoa(day),
		"verdict_hash", verdictHash,
		"passed", strconv.FormatBool(passed),
	)
}

// settlement is the claim map for one pool. The map omits people whose claim
// is zero. The sum of claims plus treasury equals the pool's total deposited.
type settlement struct {
	pay            map[address]int64
	treasury       int64
	finisherCount  int
	missed         int64
	nobodyFinished bool
}

// computeSettlement is the pure split used by Settle and by the scoreboard
// preview. An empty pool settles as zeros: nobody locked a deposit, so there
// is nothing to call a miss. A pool with people and zero finishers returns
// 96 percent of each deposit to that person.
func computeSettlement(goalID string) settlement {
	pool := poolMust(goalID)
	people := participants[goalID]
	var finisherDeposits int64
	var finisherCount int
	var missed int64
	for _, user := range people {
		commitment := commitments[goalID][user]
		if commitment == nil {
			panic("missing commitment")
		}
		if commitment.proofsPassed >= pool.requiredProofDays {
			finisherCount++
			finisherDeposits += commitment.amount
		} else {
			missed += commitment.amount
		}
	}

	pay := map[address]int64{}
	var treasuryAmount int64
	nobody := false
	if len(people) == 0 {
		missed = 0
	} else if finisherCount == 0 {
		nobody = true
		missed = pool.totalDeposited
		var assigned int64
		for _, user := range people {
			commitment := commitments[goalID][user]
			share := mulDiv(commitment.amount, FinisherShareBps, Bps)
			pay[user] = share
			assigned += share
		}
		treasuryAmount = pool.totalDeposited - assigned
	} else {
		rewardPool := mulDiv(missed, FinisherShareBps, Bps)
		var assignedRewards int64
		for _, user := range people {
			commitment := commitments[goalID][user]
			if commitment.proofsPassed >= pool.requiredProofDays {
				reward := int64(0)
				if rewardPool > 0 {
					reward = mulDiv(rewardPool, commitment.amount, finisherDeposits)
				}
				pay[user] = commitment.amount + reward
				assignedRewards += reward
			}
		}
		treasuryAmount = missed - assignedRewards
	}

	var claimSum int64
	for _, amount := range pay {
		claimSum += amount
	}
	if claimSum+treasuryAmount != pool.totalDeposited || treasuryAmount < 0 {
		panic("settlement mismatch")
	}
	return settlement{
		pay:            pay,
		treasury:       treasuryAmount,
		finisherCount:  finisherCount,
		missed:         missed,
		nobodyFinished: nobody,
	}
}

// Settle freezes the pool and writes claim amounts. Anyone may call it once
// the deadline has passed. At the deadline, joins are already closed. A second
// call aborts and moves nothing.
func Settle(cur realm, goalID string) {
	mustReady()
	pool := poolMust(goalID)
	if time.Now().Unix() < pool.deadline {
		panic("too early")
	}
	if pool.settled {
		panic("already settled")
	}

	result := computeSettlement(goalID)
	stored := claimBucket(goalID)
	for user, amount := range result.pay {
		stored[user] = amount
	}
	pool.finisherCount = result.finisherCount
	pool.missedTotal = result.missed
	pool.treasuryAccrued = result.treasury
	pool.nobodyFinished = result.nobodyFinished
	pool.settled = true
	chain.Emit(
		"PoolSettled",
		"goal_id", goalID,
		"caller", callerOf(cur).String(),
		"finisher_count", strconv.Itoa(result.finisherCount),
		"missed_total", strconv.FormatInt(result.missed, 10),
		"treasury_amount", strconv.FormatInt(result.treasury, 10),
		"nobody_finished", strconv.FormatBool(result.nobodyFinished),
	)
}

// Claim pulls the caller's settlement amount. Finishers receive their deposit
// plus their share. People who missed receive zero when somebody else
// finished, or 96 percent of their deposit when nobody finished.
// A second call aborts.
func Claim(cur realm, goalID string) {
	mustReady()
	pool := poolMust(goalID)
	if !pool.settled {
		panic("not settled")
	}
	user := callerOf(cur)
	commitment := commitmentOf(goalID, user)
	if commitment == nil || !commitment.joined {
		panic("unknown commitment")
	}
	if commitment.claimed {
		panic("already claimed")
	}
	commitment.claimed = true
	amount := int64(0)
	if bucket := claimable[goalID]; bucket != nil {
		amount = bucket[user]
	}
	sendTo(cur, user, amount)
	chain.Emit(
		"Claimed",
		"goal_id", goalID,
		"user", user.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
}

// ClaimTreasury pulls the protocol share to the treasury address fixed at
// Init. Anyone may call it. The tokens are never sent to the caller.
func ClaimTreasury(cur realm, goalID string) {
	mustReady()
	pool := poolMust(goalID)
	if !pool.settled {
		panic("not settled")
	}
	if pool.treasuryClaimed {
		panic("treasury already claimed")
	}
	pool.treasuryClaimed = true
	amount := pool.treasuryAccrued
	sendTo(cur, treasury, amount)
	chain.Emit(
		"TreasuryClaimed",
		"goal_id", goalID,
		"caller", callerOf(cur).String(),
		"treasury", treasury.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
}

func pullFrom(cur realm, from address, amount int64) {
	teller := token.RealmTeller(0, cur)
	must(teller.TransferFrom(0, cur, from, escrow, amount))
}

func sendTo(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	if token.BalanceOf(escrow) < amount {
		panic("shortfall")
	}
	teller := token.RealmTeller(0, cur)
	must(teller.Transfer(0, cur, to, amount))
}

func callerOf(cur realm) address {
	// The preprocessor only allows `cur` or `cross(rlm)` as this argument.
	// IsCurrent still rejects a realm value that is not the current frame.
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	addr := cur.Previous().Address()
	if !addr.IsValid() {
		panic("invalid caller")
	}
	return addr
}

func mustReady() {
	if !ready {
		panic("not ready")
	}
}

func mustAdmin(cur realm) {
	if callerOf(cur) != admin {
		panic("not admin")
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func poolMust(goalID string) *Pool {
	pool := pools[goalID]
	if pool == nil || !pool.opened {
		panic("pool not open")
	}
	return pool
}

func commitmentBucket(goalID string) map[address]*Commitment {
	bucket := commitments[goalID]
	if bucket == nil {
		bucket = map[address]*Commitment{}
		commitments[goalID] = bucket
	}
	return bucket
}

func claimBucket(goalID string) map[address]int64 {
	bucket := claimable[goalID]
	if bucket == nil {
		bucket = map[address]int64{}
		claimable[goalID] = bucket
	}
	return bucket
}

func commitmentOf(goalID string, user address) *Commitment {
	bucket := commitments[goalID]
	if bucket == nil {
		return nil
	}
	return bucket[user]
}

func proofSeen(goalID string, user address, day int) bool {
	byUser := proofRecorded[goalID]
	if byUser == nil {
		return false
	}
	days := byUser[user]
	if days == nil {
		return false
	}
	return days[day]
}

func proofPassed(goalID string, user address, day int) bool {
	byUser := proofPassedBit[goalID]
	if byUser == nil {
		return false
	}
	days := byUser[user]
	if days == nil {
		return false
	}
	return days[day]
}

func setProof(goalID string, user address, day int, verdictHash string, passed bool) {
	byUser := proofRecorded[goalID]
	if byUser == nil {
		byUser = map[address]map[int]bool{}
		proofRecorded[goalID] = byUser
	}
	days := byUser[user]
	if days == nil {
		days = map[int]bool{}
		byUser[user] = days
	}
	days[day] = true

	hashes := verdictHashes[goalID]
	if hashes == nil {
		hashes = map[address]map[int]string{}
		verdictHashes[goalID] = hashes
	}
	perDay := hashes[user]
	if perDay == nil {
		perDay = map[int]string{}
		hashes[user] = perDay
	}
	perDay[day] = verdictHash

	passedByUser := proofPassedBit[goalID]
	if passedByUser == nil {
		passedByUser = map[address]map[int]bool{}
		proofPassedBit[goalID] = passedByUser
	}
	passedDays := passedByUser[user]
	if passedDays == nil {
		passedDays = map[int]bool{}
		passedByUser[user] = passedDays
	}
	if passed {
		passedDays[day] = true
	}
}

func validGoal(id string) bool {
	if len(id) < 1 || len(id) > maxGoalLen {
		return false
	}
	for _, c := range id {
		switch {
		case c >= 'a' && c <= 'z':
		case c >= 'A' && c <= 'Z':
		case c >= '0' && c <= '9':
		case c == '_' || c == '-' || c == '.':
		default:
			return false
		}
	}
	return true
}

func validVerdict(hash string) bool {
	if len(hash) < 1 || len(hash) > maxVerdictLen {
		return false
	}
	for _, c := range hash {
		if c < 0x20 || c > 0x7e {
			return false
		}
	}
	return true
}
