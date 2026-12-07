package epoch

// Epoch — a pro-rata reward round whose denominator is frozen when the round
// closes, so a late staker cannot dilute the people who were there.
//
// Three choices decide whether pro-rata distribution is fair:
//
//   * the denominator is the total stake at the moment the round closed, not the
//     total at claim time. If late stakes count, the last person to join takes a
//     share of rewards that were earned before they arrived.
//   * a claim is one per address per round, and a claim after the denominator
//     froze pays exactly stake*frozenReward/frozenTotal. The payout is a pure
//     function of two frozen numbers, so two claimants cannot disagree about it.
//   * an empty round pays nothing rather than dividing by zero: a round with no
//     stake closes with a total of 0 and every claim is refused, not zero-paid
//     with a special case in the caller.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"strconv"
)

// Staker is one row of the live stake table.
type Staker struct {
	Who    string
	Amount int64
}

// Round is one reward round.
type Round struct {
	Reward   int64
	Closed   bool
	Total    int64
	Snap     []Staker // the frozen table, filled at close
	Claimed  []string
}

var (
	stakers []Staker // live stakes, shared by every round
	rounds  []Round
)

func findStake(who string) int {
	for i := 0; i < len(stakers); i++ {
		if stakers[i].Who == who {
			return i
		}
	}
	return -1
}

// Stake adds to the caller's live stake. It changes future rounds only: a closed
// round keeps the table it froze.
func Stake(cur realm, amount int64) int64 {
	who := cur.Previous().Address().String()
	if amount <= 0 {
		panic("epoch: amount must be positive")
	}
	i := findStake(who)
	if i < 0 {
		stakers = append(stakers, Staker{Who: who, Amount: amount})
		return amount
	}
	stakers[i].Amount += amount
	return stakers[i].Amount
}

// Unstake removes from the caller's live stake.
func Unstake(cur realm, amount int64) int64 {
	who := cur.Previous().Address().String()
	if amount <= 0 {
		panic("epoch: amount must be positive")
	}
	i := findStake(who)
	if i < 0 || stakers[i].Amount < amount {
		panic("epoch: not enough staked")
	}
	stakers[i].Amount -= amount
	return stakers[i].Amount
}

// OpenRound appends a round with a reward and no stake table yet.
func OpenRound(cur realm, reward int64) int {
	if reward <= 0 {
		panic("epoch: reward must be positive")
	}
	rounds = append(rounds, Round{Reward: reward})
	return len(rounds) - 1
}

// Close freezes the current stake table into the round. Closing twice is
// refused: the second close would either recompute a frozen denominator or be a
// silent no-op that looks like it did something.
func Close(cur realm, idx int) int64 {
	if idx < 0 || idx >= len(rounds) {
		panic("epoch: no such round")
	}
	if rounds[idx].Closed {
		panic("epoch: the round is already closed")
	}
	snap := make([]Staker, len(stakers))
	var total int64
	for i := 0; i < len(stakers); i++ {
		snap[i] = Staker{Who: stakers[i].Who, Amount: stakers[i].Amount}
		total += stakers[i].Amount
	}
	rounds[idx].Snap = snap
	rounds[idx].Total = total
	rounds[idx].Closed = true
	return total
}

// ShareOf is what who is owed from a closed round — a pure function of the frozen
// reward and the frozen table.
func ShareOf(idx int, who string) int64 {
	if idx < 0 || idx >= len(rounds) || !rounds[idx].Closed {
		return 0
	}
	r := rounds[idx]
	if r.Total <= 0 {
		return 0
	}
	for i := 0; i < len(r.Snap); i++ {
		if r.Snap[i].Who == who {
			return (r.Reward * r.Snap[i].Amount) / r.Total
		}
	}
	return 0
}

// Claim pays who once for a closed round.
func Claim(cur realm, idx int) int64 {
	who := cur.Previous().Address().String()
	if idx < 0 || idx >= len(rounds) {
		panic("epoch: no such round")
	}
	if !rounds[idx].Closed {
		panic("epoch: the round is not closed yet")
	}
	if rounds[idx].Total <= 0 {
		panic("epoch: the round has no stake to pay")
	}
	for i := 0; i < len(rounds[idx].Claimed); i++ {
		if rounds[idx].Claimed[i] == who {
			panic("epoch: already claimed this round")
		}
	}
	amt := ShareOf(idx, who)
	if amt <= 0 {
		panic("epoch: nothing to claim")
	}
	rounds[idx].Claimed = append(rounds[idx].Claimed, who)
	return amt
}

// ---- reads -----------------------------------------------------------------

func RoundCount() int { return len(rounds) }

func IsClosed(idx int) bool {
	if idx < 0 || idx >= len(rounds) {
		return false
	}
	return rounds[idx].Closed
}

func FrozenTotal(idx int) int64 {
	if idx < 0 || idx >= len(rounds) {
		return 0
	}
	return rounds[idx].Total
}

func LiveStake(who string) int64 {
	i := findStake(who)
	if i < 0 {
		return 0
	}
	return stakers[i].Amount
}

func LiveTotal() int64 {
	var t int64
	for i := 0; i < len(stakers); i++ {
		t += stakers[i].Amount
	}
	return t
}

func ClaimCount(idx int) int {
	if idx < 0 || idx >= len(rounds) {
		return 0
	}
	return len(rounds[idx].Claimed)
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Epoch\n\nPro-rata rewards over a stake table frozen when the round closes.\n\n"
	s += "live stake total " + strconv.FormatInt(LiveTotal(), 10) + "\n\n"
	if len(rounds) == 0 {
		return s + "No rounds yet.\n"
	}
	s += "| # | reward | closed | frozen total | claims |\n|---|---|---|---|---|\n"
	for i := 0; i < len(rounds); i++ {
		r := rounds[i]
		closed := "no"
		if r.Closed {
			closed = "yes"
		}
		s += "| " + strconv.Itoa(i) + " | " + strconv.FormatInt(r.Reward, 10) + " | " + closed +
			" | " + strconv.FormatInt(r.Total, 10) + " | " + strconv.Itoa(len(r.Claimed)) + " |\n"
	}
	return s
}
