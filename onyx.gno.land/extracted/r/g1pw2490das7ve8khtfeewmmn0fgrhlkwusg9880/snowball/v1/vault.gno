// Realm snowball is an auto-compounding vault for GnoSwap GNS staking.
//
// Stakers deposit GNS and receive shares. The vault stakes in GnoSwap's governance
// staker under its own address. Anyone may call Harvest: it claims the vault's GNS
// emission reward, pays the caller a 0.5% bounty and restakes the rest, so every
// share is worth more GNS over time without anyone claiming by hand. Withdrawals go
// through GnoSwap's 7-day unstaking lockup and are paid in order by Claim.
//
// There is no admin, no fee switch and no upgrade path.
package snowball

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	sb "gno.land/p/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/snowball/v1"
	"gno.land/r/gnoswap/gns"
	staker "gno.land/r/gnoswap/gov/staker"
)

const (
	RealmPath  = "gno.land/r/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/snowball/v1"
	StakerPath = "gno.land/r/gnoswap/gov/staker"
	// BountyBps is the share of each harvest paid to whoever calls Harvest.
	BountyBps int64 = 50
	// MinAmount is the smallest deposit or withdrawal (1 GNS), except a full exit.
	// It stops dust requests from flooding the withdrawal queue.
	MinAmount = sb.Unit
	// maxPayouts caps how many requests one Claim pays, so its gas stays bounded.
	maxPayouts = 30
	maxHistory = 50
)

// HarvestRecord is one compounding event, kept for the history and the APR estimate.
type HarvestRecord struct {
	Height int64
	Time   int64
	Reward int64 // GNS claimed
	Bounty int64 // paid to the caller
	Keeper address
	Assets int64 // vault assets after restaking
	Shares int64 // share supply at that moment
}

var (
	vault      = chain.PackageAddress(RealmPath)
	stakerAddr = chain.PackageAddress(StakerPath)

	shares      avl.Tree // address string -> int64
	totalShares int64
	staked      int64 // GNS this vault has delegated and not undelegated
	unbonding   int64 // GNS undelegated, waiting for GnoSwap's lockup
	queue       = &sb.Queue{}

	harvests      []HarvestRecord
	totalReward   int64
	totalBounty   int64
	depositors    int
	createdAt     = time.Now().Unix()
)

// Deposit moves amount GNS from the caller into the vault and mints shares. The caller
// must first approve this realm's address to spend that GNS on gno.land/r/gnoswap/gns.
func Deposit(cur realm, amount int64) int64 {
	if amount <= 0 {
		panic("snowball: amount must be positive")
	}
	if amount < MinAmount {
		panic("snowball: deposit at least 1 GNS")
	}
	caller := cur.Previous().Address()
	minted := sb.SharesFor(amount, totalShares, pricingAssets())
	if minted <= 0 {
		panic("snowball: deposit too small to mint a share")
	}
	gns.TransferFrom(cross(cur), caller, vault, amount)
	if sharesOf(caller) == 0 {
		depositors++
	}
	setShares(caller, sharesOf(caller)+minted)
	totalShares += minted
	stakeIdle(cur)
	chain.Emit("Deposit", "owner", caller.String(), "assets", itoa(amount), "shares", itoa(minted))
	return minted
}

// RequestWithdraw burns shares and queues their GNS. If the vault holds enough unstaked
// GNS the request is ready at once; otherwise it unstakes and waits out the lockup.
func RequestWithdraw(cur realm, amount int64) int64 {
	caller := cur.Previous().Address()
	have := sharesOf(caller)
	if amount <= 0 || amount > have {
		panic("snowball: not enough shares")
	}
	assets := sb.AssetsFor(amount, totalShares, pricingAssets())
	if assets <= 0 || (assets < MinAmount && amount != have) {
		panic("snowball: withdraw at least 1 GNS, or everything")
	}
	setShares(caller, have-amount)
	totalShares -= amount
	if have == amount {
		depositors--
	}

	readyAt := time.Now().Unix()
	if assets > freeIdle() {
		readyAt += staker.GetUnDelegationLockupPeriod()
	}
	// GNS already unbonding counts as cover: earlier requests' unstaking is not repeated.
	if need := assets - (idle() + unbonding - queue.Total()); need > 0 {
		un := sb.RoundUpUnit(need)
		if un > staked {
			un = staked
		}
		if un > 0 {
			staker.Undelegate(cross(cur), vault, un)
			staked -= un
			unbonding += un
		}
	}
	r := queue.Push(caller, assets, readyAt)
	chain.Emit("WithdrawRequested", "owner", caller.String(), "id", itoa(r.ID),
		"shares", itoa(amount), "assets", itoa(assets), "readyAt", itoa(readyAt))
	return assets
}

// Claim collects GNS whose lockup has ended and pays ready requests in order, up to
// maxPayouts per call. Anyone may call it; GNS always goes to the request's owner.
func Claim(cur realm) int64 {
	collected := staker.CollectUndelegatedGns(cross(cur))
	unbonding -= collected
	if unbonding < 0 {
		unbonding = 0
	}
	var paid int64
	for _, r := range queue.Release(time.Now().Unix(), idle(), maxPayouts) {
		gns.Transfer(cross(cur), r.Owner, r.Assets)
		paid += r.Assets
		chain.Emit("WithdrawPaid", "owner", r.Owner.String(), "id", itoa(r.ID), "assets", itoa(r.Assets))
	}
	return paid
}

// Harvest claims the vault's GNS reward, pays the caller BountyBps of it and restakes
// everything else. Rewards in other tokens (GnoSwap protocol fees) are not compounded and
// stay in the vault; see the README.
func Harvest(cur realm) int64 {
	caller := cur.Previous().Address()
	before := gns.BalanceOf(vault)
	staker.CollectReward(cross(cur))
	reward := gns.BalanceOf(vault) - before
	bounty, _ := sb.SplitBounty(reward, BountyBps)
	if bounty > 0 {
		gns.Transfer(cross(cur), caller, bounty)
	}
	stakeIdle(cur)
	if reward > 0 {
		totalReward += reward
		totalBounty += bounty
		recordHarvest(HarvestRecord{
			Height: heightNow(), Time: time.Now().Unix(), Reward: reward, Bounty: bounty,
			Keeper: caller, Assets: totalAssets(), Shares: totalShares,
		})
	}
	chain.Emit("Harvest", "keeper", caller.String(), "reward", itoa(reward), "bounty", itoa(bounty))
	return reward
}

// stakeIdle delegates every whole GNS the vault holds that no withdrawal is waiting for.
func stakeIdle(cur realm) {
	amt := sb.Stakeable(freeIdle())
	if amt <= 0 {
		return
	}
	gns.Approve(cross(cur), stakerAddr, amt)
	staker.Delegate(cross(cur), vault, amt, "")
	staked += amt
}

func recordHarvest(h HarvestRecord) {
	harvests = append(harvests, h)
	if len(harvests) > maxHistory {
		harvests = append([]HarvestRecord{}, harvests[len(harvests)-maxHistory:]...)
	}
}

func idle() int64 { return gns.BalanceOf(vault) }

// freeIdle is unstaked GNS in the vault that no queued withdrawal is owed.
func freeIdle() int64 { return idle() - queue.Total() }

// totalAssets is all GNS that belongs to shareholders: staked, unbonding and idle,
// minus what queued withdrawals are owed.
func totalAssets() int64 {
	t := staked + unbonding + idle() - queue.Total()
	if t < 0 {
		return 0
	}
	return t
}

// pricingAssets is totalAssets plus the GNS reward already earned but not harvested yet,
// net of the harvest bounty. Deposits and withdrawals are priced on it, so a deposit just
// before a harvest pays for that reward instead of taking a cut of it.
func pricingAssets() int64 {
	_, rest := sb.SplitBounty(pendingReward(), BountyBps)
	return totalAssets() + rest
}

func pendingReward() int64 {
	r, _, err := staker.GetClaimableRewardByAddress(vault)
	if err != nil || r < 0 {
		return 0
	}
	return r
}

func sharesOf(a address) int64 {
	v := shares.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func setShares(a address, n int64) {
	if n == 0 {
		shares.Remove(a.String())
		return
	}
	shares.Set(a.String(), n)
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
