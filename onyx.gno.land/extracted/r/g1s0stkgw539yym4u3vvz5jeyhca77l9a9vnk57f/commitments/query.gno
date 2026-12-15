// SPDX-License-Identifier: MIT

package commitments

import "time"

// ChainTime is the current block time as unix seconds.
func ChainTime() int64 {
	return time.Now().Unix()
}

func Ready() bool { return ready }

func Admin() address { return admin }

func Treasury() address { return treasury }

func Verifier() address { return verifier }

func EscrowAddress() address { return escrow }

func TokenKey() string { return tokenKey }

func SelfPath() string { return selfPath }

func TotalSupply() int64 {
	mustReady()
	return token.TotalSupply()
}

func BalanceOf(addr address) int64 {
	mustReady()
	return token.BalanceOf(addr)
}

func AllowanceOf(owner, spender address) int64 {
	mustReady()
	return token.Allowance(owner, spender)
}

func PoolOpened(goalID string) bool {
	pool := pools[goalID]
	return pool != nil && pool.opened
}

func PoolDeadline(goalID string) int64 {
	return poolMust(goalID).deadline
}

func RequiredProofDays(goalID string) int {
	return poolMust(goalID).requiredProofDays
}

func TotalDeposited(goalID string) int64 {
	return poolMust(goalID).totalDeposited
}

func Settled(goalID string) bool {
	return poolMust(goalID).settled
}

func FinisherCount(goalID string) int {
	return poolMust(goalID).finisherCount
}

func MissedTotal(goalID string) int64 {
	return poolMust(goalID).missedTotal
}

func TreasuryAccrued(goalID string) int64 {
	return poolMust(goalID).treasuryAccrued
}

func TreasuryClaimed(goalID string) bool {
	return poolMust(goalID).treasuryClaimed
}

func NobodyFinished(goalID string) bool {
	return poolMust(goalID).nobodyFinished
}

func ParticipantCount(goalID string) int {
	poolMust(goalID)
	return len(participants[goalID])
}

func ParticipantAt(goalID string, index int) address {
	poolMust(goalID)
	people := participants[goalID]
	if index < 0 || index >= len(people) {
		panic("index out of range")
	}
	return people[index]
}

func Joined(goalID string, user address) bool {
	commitment := commitmentOf(goalID, user)
	return commitment != nil && commitment.joined
}

func CommitmentAmount(goalID string, user address) int64 {
	commitment := commitmentOf(goalID, user)
	if commitment == nil {
		return 0
	}
	return commitment.amount
}

func ProofsPassed(goalID string, user address) int {
	commitment := commitmentOf(goalID, user)
	if commitment == nil {
		return 0
	}
	return commitment.proofsPassed
}

func ProofsRecorded(goalID string, user address) int {
	commitment := commitmentOf(goalID, user)
	if commitment == nil {
		return 0
	}
	return commitment.proofsRecorded
}

func HasClaimed(goalID string, user address) bool {
	commitment := commitmentOf(goalID, user)
	return commitment != nil && commitment.claimed
}

func ClaimableOf(goalID string, user address) int64 {
	bucket := claimable[goalID]
	if bucket == nil {
		return 0
	}
	return bucket[user]
}

func IsProofRecorded(goalID string, user address, day int) bool {
	return proofSeen(goalID, user, day)
}

func VerdictHash(goalID string, user address, day int) string {
	byUser := verdictHashes[goalID]
	if byUser == nil {
		return ""
	}
	days := byUser[user]
	if days == nil {
		return ""
	}
	return days[day]
}

func IsFinisher(goalID string, user address) bool {
	pool := pools[goalID]
	commitment := commitmentOf(goalID, user)
	if pool == nil || commitment == nil || !commitment.joined {
		return false
	}
	return pool.requiredProofDays > 0 && commitment.proofsPassed >= pool.requiredProofDays
}

// PreviewClaimable is the amount user would claim if the pool were settled
// now. After settlement it is the stored claim, which is what Claim sends.
func PreviewClaimable(goalID string, user address) int64 {
	return previewResult(goalID).pay[user]
}

// PreviewTreasury is the treasury share for a settlement now, or the stored
// share after Settle.
func PreviewTreasury(goalID string) int64 {
	return previewResult(goalID).treasury
}

// PreviewFinisherCount is how many people have passed every required day.
func PreviewFinisherCount(goalID string) int {
	return previewResult(goalID).finisherCount
}

// PreviewMissedTotal is the deposits of people who have not finished.
// When nobody has finished it is the whole pool.
func PreviewMissedTotal(goalID string) int64 {
	return previewResult(goalID).missed
}

// PreviewNobodyFinished reports the nobody-finished rule for a settlement now.
func PreviewNobodyFinished(goalID string) bool {
	return previewResult(goalID).nobodyFinished
}

// Standing is the scoreboard label for a person in a pool.
// finisher, short, in progress, missed, or not joined.
func Standing(goalID string, user address) string {
	pool := pools[goalID]
	commitment := commitmentOf(goalID, user)
	if pool == nil || !pool.opened || commitment == nil || !commitment.joined {
		return "not joined"
	}
	return standingOf(pool, commitment)
}

func previewResult(goalID string) settlement {
	pool := poolMust(goalID)
	if !pool.settled {
		return computeSettlement(goalID)
	}
	pay := map[address]int64{}
	if bucket := claimable[goalID]; bucket != nil {
		for _, user := range participants[goalID] {
			if amount := bucket[user]; amount != 0 {
				pay[user] = amount
			}
		}
	}
	return settlement{
		pay:            pay,
		treasury:       pool.treasuryAccrued,
		finisherCount:  pool.finisherCount,
		missed:         pool.missedTotal,
		nobodyFinished: pool.nobodyFinished,
	}
}

func standingOf(pool *Pool, commitment *Commitment) string {
	if commitment.proofsPassed >= pool.requiredProofDays {
		return "finisher"
	}
	if pool.settled {
		return "missed"
	}
	if commitment.proofsRecorded >= pool.requiredProofDays {
		return "short"
	}
	return "in progress"
}

func PoolCount() int { return len(poolOrder) }

func PoolAt(index int) string {
	if index < 0 || index >= len(poolOrder) {
		panic("index out of range")
	}
	return poolOrder[index]
}
