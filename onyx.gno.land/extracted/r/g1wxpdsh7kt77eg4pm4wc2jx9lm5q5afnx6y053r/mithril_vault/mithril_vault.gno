// Package mithril_vault is the Mithril Vault for Tavern Finance
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// Stake ALE and earn a share of the REAL swap fees TavernSwap
// forwards to this realm (1/6 of its 0.3% fee, in GNOT and ALE).
// There is no promised APY and no minted yield: rewards exist only
// when swaps actually happened. Until the first fee arrives, pending
// rewards are exactly zero, and the UI shows that.
//
// How fees reach stakers (no cross-realm calls needed):
//   - TavernSwap sends its fee cut to this realm's address on every
//     swap (the address is derived from this realm's path).
//   - SyncFees() — called at the start of every Stake/Unstake/Claim,
//     and callable by anyone — diffs this realm's balances against
//     what is already accounted for. New GNOT/ALE is folded into a
//     per-share accumulator (classic reward-per-token accounting).
//   - A user's pending reward is stake*accPerShare/scale - rewardDebt.
//
// ALE sent to this realm outside staking is treated as fee revenue;
// that is documented, not hidden.
//
// Integer safety: the accumulator scale is 1e6, so stake*accPerShare
// is computed split (stake/scale*acc + stake%scale*acc/scale) and
// stays in int64 for testnet-scale amounts. Sub-base-unit dust stays
// in the vault.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Every state-changing entry requires cur.Previous().IsUserCall().
//   - GNOT balances are read with a readonly banker's GetCoin, never
//     GetCoins().AmountOf on a caller-supplied address.
//   - Getters return values/copies, never pointers to internal state.
//   - Render shows only numbers and bech32 addresses.
package mithril_vault

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Vault parameters.
const (
	scale    = int64(1000000) // accumulator scale (1e6)
	minStake = int64(1000000) // 1 ALE minimum stake (base units)
)

// aleTokenKey is the grc20reg lookup key for ALE. Tests override it
// with the test20 token key.
var aleTokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE"

var (
	totalStaked      int64
	accPerShareGnot  int64 // cumulative GNOT fees per staked ALE base unit, x1e6
	accPerShareAle   int64 // cumulative ALE fees per staked ALE base unit, x1e6
	accGnotFees      int64 // cumulative GNOT fees folded into the accumulator
	accAleFees       int64 // cumulative ALE fees folded into the accumulator
	totalClaimedGnot int64
	totalClaimedAle  int64
	firstFeeHeight   int64 // block height of the first synced fee (0 = none yet)

	stake          map[address]int64
	rewardDebtGnot map[address]int64
	rewardDebtAle  map[address]int64
	claimedGnot    map[address]int64
	claimedAle     map[address]int64
)

func init() {
	stake = make(map[address]int64)
	rewardDebtGnot = make(map[address]int64)
	rewardDebtAle = make(map[address]int64)
	claimedGnot = make(map[address]int64)
	claimedAle = make(map[address]int64)
}

// aleToken resolves ALE through the GRC20 registry.
func aleToken() *grc20.Token {
	return grc20reg.MustGet(aleTokenKey)
}

// aleTeller is a teller bound to this realm's address.
func aleTeller(cur realm) grc20.Teller {
	return aleToken().RealmTeller(0, cur)
}

// mulDiv computes a*b/scale in int64 without overflowing, by
// splitting a. The result is exact except for sub-unit truncation.
func mulDiv(a, b, scale int64) int64 {
	return a/scale*b + a%scale*b/scale
}

// SyncFees folds newly arrived swap fees into the per-share
// accumulators. Anyone may call it; Stake/Unstake/Claim call it
// first. Fees that arrive while nobody is staked wait here until the
// next stake, then start accruing to stakers.
func SyncFees(cur realm) {
	vault := cur.Address()
	readBanker := banker.NewReadonlyBanker()
	gnotBal := readBanker.GetCoin(vault, "ugnot")
	aleBal := aleToken().BalanceOf(vault)
	// Balance = fees received - fees claimed. What is already in the
	// accumulator is accFees - claimed, so new fees are the difference.
	newGnot := gnotBal - accGnotFees + totalClaimedGnot
	newAle := aleBal - totalStaked - accAleFees + totalClaimedAle
	if newGnot < 0 {
		newGnot = 0
	}
	if newAle < 0 {
		newAle = 0
	}
	if newGnot == 0 && newAle == 0 {
		return
	}
	if firstFeeHeight == 0 {
		firstFeeHeight = runtime.ChainHeight()
	}
	if totalStaked == 0 {
		// Nobody to pay yet: leave the fees unsynced; the next sync
		// after a stake picks them up.
		return
	}
	if newGnot > 0 {
		accPerShareGnot += mulDiv(newGnot, scale, totalStaked)
		accGnotFees += newGnot
	}
	if newAle > 0 {
		accPerShareAle += mulDiv(newAle, scale, totalStaked)
		accAleFees += newAle
	}
}

// pendingOf returns a user's unclaimed rewards (GNOT, ALE).
func pendingOf(user address) (gnot, ale int64) {
	s := stake[user]
	if s == 0 {
		return 0, 0
	}
	gnot = mulDiv(s, accPerShareGnot, scale) - rewardDebtGnot[user]
	ale = mulDiv(s, accPerShareAle, scale) - rewardDebtAle[user]
	if gnot < 0 {
		gnot = 0
	}
	if ale < 0 {
		ale = 0
	}
	return gnot, ale
}

// claimFor pays a user's pending rewards and refreshes their debt
// snapshot. The caller must have synced fees first.
func claimFor(cur realm, user address) (gnot, ale int64) {
	gnot, ale = pendingOf(user)
	if gnot > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), user, chain.Coins{chain.NewCoin("ugnot", gnot)})
		totalClaimedGnot += gnot
		claimedGnot[user] += gnot
	}
	if ale > 0 {
		checkErr(aleTeller(cur).Transfer(0, cur, user, ale))
		totalClaimedAle += ale
		claimedAle[user] += ale
	}
	rewardDebtGnot[user] = mulDiv(stake[user], accPerShareGnot, scale)
	rewardDebtAle[user] = mulDiv(stake[user], accPerShareAle, scale)
	return gnot, ale
}

// Stake locks approved ALE in the vault.
func Stake(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Stake must be called directly by a user")
	}
	if amount < minStake {
		panic("stake at least 1 ALE (1000000 base units)")
	}
	SyncFees(cur)
	caller := cur.Previous().Address()
	checkErr(aleTeller(cur).TransferFrom(0, cur, caller, cur.Address(), amount))
	stake[caller] += amount
	totalStaked += amount
	rewardDebtGnot[caller] = mulDiv(stake[caller], accPerShareGnot, scale)
	rewardDebtAle[caller] = mulDiv(stake[caller], accPerShareAle, scale)
	return stake[caller]
}

// Unstake unlocks ALE and auto-claims pending rewards.
func Unstake(cur realm, amount int64) (returned, gnot, ale int64) {
	if !cur.Previous().IsUserCall() {
		panic("Unstake must be called directly by a user")
	}
	if amount <= 0 {
		panic("unstake a positive amount")
	}
	SyncFees(cur)
	caller := cur.Previous().Address()
	if amount > stake[caller] {
		panic("not enough staked ALE")
	}
	gnot, ale = claimFor(cur, caller)
	stake[caller] -= amount
	totalStaked -= amount
	rewardDebtGnot[caller] = mulDiv(stake[caller], accPerShareGnot, scale)
	rewardDebtAle[caller] = mulDiv(stake[caller], accPerShareAle, scale)
	checkErr(aleTeller(cur).Transfer(0, cur, caller, amount))
	return amount, gnot, ale
}

// Claim pays out pending fee rewards without unstaking.
func Claim(cur realm) (gnot, ale int64) {
	if !cur.Previous().IsUserCall() {
		panic("Claim must be called directly by a user")
	}
	SyncFees(cur)
	return claimFor(cur, cur.Previous().Address())
}

// StakeOf returns a user's staked ALE (base units).
func StakeOf(user address) int64 { return stake[user] }

// PendingRewards returns a user's unclaimed rewards (GNOT, ALE).
// Note: this reads the last synced accumulator; call SyncFees (or
// Stake/Unstake/Claim) first to include the newest fees.
func PendingRewards(user address) (gnot, ale int64) {
	return pendingOf(user)
}

// ClaimedOf returns a user's cumulative claimed rewards (GNOT, ALE).
func ClaimedOf(user address) (gnot, ale int64) {
	return claimedGnot[user], claimedAle[user]
}

// VaultStats returns (totalStaked, GNOT fees synced, ALE fees synced,
// GNOT claimed, ALE claimed, first fee block height).
func VaultStats() (staked, gnotFees, aleFees, gnotClaimed, aleClaimed, firstHeight int64) {
	return totalStaked, accGnotFees, accAleFees, totalClaimedGnot, totalClaimedAle, firstFeeHeight
}

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Mithril Vault\n\n")
	b.WriteString("Stake ALE, earn a share of real TavernSwap fees. No promised APY — rewards exist only when swaps happened.\n\n")
	b.WriteString("Total staked: " + strconv.FormatInt(totalStaked, 10) + " ALE base units\n")
	b.WriteString("Fees distributed: " + strconv.FormatInt(accGnotFees, 10) + " ugnot / " +
		strconv.FormatInt(accAleFees, 10) + " ALE · Claimed: " +
		strconv.FormatInt(totalClaimedGnot, 10) + " ugnot / " +
		strconv.FormatInt(totalClaimedAle, 10) + " ALE\n")
	if firstFeeHeight == 0 {
		b.WriteString("No swap fees have arrived yet — pending rewards are zero.\n")
	} else {
		b.WriteString("First fee at height " + strconv.FormatInt(firstFeeHeight, 10) + ".\n")
	}
	b.WriteString("\n## Use it\n\n")
	b.WriteString("- `Stake(amount)` (approve ALE first, min 1 ALE)\n")
	b.WriteString("- `Unstake(amount)` — returns ALE and auto-claims rewards\n")
	b.WriteString("- `Claim()` — claim fee rewards without unstaking\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
