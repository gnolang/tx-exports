package backed

// Reward drops. The creator funds a pool of a registered GRC20 token before the
// drop opens; the eligible passes are the confirmed ones that exist at that
// moment. The current holder of an eligible pass claims once. What nobody
// claimed returns to the creator after the claim deadline.

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	MinClaimWindow int64 = 120
	MaxClaimWindow int64 = 365 * 24 * 3600
	MaxDrops             = 12
	maxReward      int64 = 1_000_000_000_000_000
)

type drop struct {
	id       uint64
	campaign uint64
	creator  address

	title    string
	token    string // grc20reg key
	symbol   string
	decimals int
	perTier  []int64 // reward per pass of each tier, 0 for none

	snapshot uint64 // passes with an id up to this one are eligible
	eligible int
	claimed  int

	pool     int64
	paid     int64
	returned int64

	openedAt int64
	deadline int64

	claims avl.Tree // key(pass id) -> *claim
}

type claim struct {
	by     address
	amount int64
	at     int64
}

var (
	drops    avl.Tree // key(id) -> *drop
	lastDrop uint64
)

// OpenDrop funds and opens a reward drop. perTier lists the reward for each
// tier in base units of the token, separated by commas ("0,5,20,50"). Before
// calling, the creator must approve this realm on the token for the total:
// reward per tier times the passes already issued in that tier.
func OpenDrop(cur realm, campaignID uint64, title, tokenKey, perTier string, claimSeconds int64) uint64 {
	creator := userCaller(cur)
	refuseCoins(cur)
	c := mustCampaign(campaignID)
	c.settle()
	if creator != c.creator {
		panic("only the creator can open a drop")
	}
	if c.model == ModelCharity {
		panic("charity campaigns have no token rewards")
	}
	if c.model == ModelGoal && c.status != StatusFunded {
		panic("a goal campaign must be funded before a drop opens")
	}
	if len(c.drops) >= MaxDrops {
		panic("drop limit reached")
	}
	if claimSeconds < MinClaimWindow || claimSeconds > MaxClaimWindow {
		panic("claim window must be between 2 minutes and 365 days")
	}

	parts := strings.Split(perTier, ",")
	if len(parts) != len(c.tiers) {
		panic("give one reward per tier")
	}
	per := make([]int64, len(parts))
	var pool int64
	eligible := 0
	for i, s := range parts {
		v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
		if err != nil || v < 0 || v > maxReward {
			panic("bad reward amount")
		}
		per[i] = v
		n := int64(c.tiers[i].minted)
		if v == 0 || n == 0 {
			continue
		}
		if v > maxReward/n || pool > maxReward-v*n {
			panic("reward pool is too large")
		}
		pool += v * n
		eligible += int(n)
	}
	if pool == 0 {
		panic("no issued pass is eligible")
	}

	token := grc20reg.Get(tokenKey)
	if token == nil {
		panic("token is not registered in grc20reg")
	}

	lastDrop++
	d := &drop{
		id:       lastDrop,
		campaign: c.id,
		creator:  creator,
		title:    cleanLine(title, "title", MaxTitle),
		token:    tokenKey,
		symbol:   token.GetSymbol(),
		decimals: token.GetDecimals(),
		perTier:  per,
		snapshot: lastPledge,
		eligible: eligible,
		pool:     pool,
		openedAt: time.Now().Unix(),
	}
	d.deadline = d.openedAt + claimSeconds
	drops.Set(key(d.id), d)
	c.drops = append(c.drops, d.id)

	// Pull the whole pool now. This panics, and undoes the drop, when the
	// allowance or the balance is short.
	grc20reg.TransferFrom(0, cur, tokenKey, creator, cur.Address(), pool)

	chain.Emit("DropOpened", "drop", num(d.id), "campaign", num(c.id), "token", tokenKey, "pool", i64(pool))
	return d.id
}

// ClaimDrop pays the reward of one pass to its current holder.
func ClaimDrop(cur realm, dropID, passID uint64) int64 {
	refuseCoins(cur)
	d := mustDrop(dropID)
	caller := cur.Previous().Address()
	amount, reason := d.rewardFor(passID)
	if reason != "" {
		panic(reason)
	}
	if ownerOf(passID) != caller {
		panic("only the current holder of the pass can claim")
	}
	d.claims.Set(key(passID), &claim{by: caller, amount: amount, at: time.Now().Unix()})
	d.claimed++
	d.paid += amount
	grc20reg.Transfer(0, cur, d.token, caller, amount)
	chain.Emit("Claimed", "drop", num(d.id), "pass", num(passID), "to", caller.String(), "amount", i64(amount))
	return amount
}

// ReclaimDrop returns the unclaimed part of a pool to the creator after the
// claim deadline.
func ReclaimDrop(cur realm, dropID uint64) int64 {
	refuseCoins(cur)
	d := mustDrop(dropID)
	if cur.Previous().Address() != d.creator {
		panic("only the creator can reclaim a pool")
	}
	if time.Now().Unix() < d.deadline {
		panic("passes can still claim")
	}
	left := d.pool - d.paid - d.returned
	if left <= 0 {
		panic("nothing left in the pool")
	}
	d.returned += left
	grc20reg.Transfer(0, cur, d.token, d.creator, left)
	chain.Emit("DropReclaimed", "drop", num(d.id), "amount", i64(left))
	return left
}

// rewardFor says what a pass could claim from a drop now, or why it cannot.
// It does not look at who holds the pass.
func (d *drop) rewardFor(passID uint64) (int64, string) {
	p, ok := pledges.Get(key(passID)).(*pledge)
	if !ok || p.campaign != d.campaign {
		return 0, "this pass belongs to another campaign"
	}
	if passID > d.snapshot {
		return 0, "this pass was issued after the drop opened"
	}
	if p.refunded {
		return 0, "this contribution was refunded"
	}
	if d.perTier[p.tier] == 0 {
		return 0, "this tier is not part of the drop"
	}
	if d.claims.Has(key(passID)) {
		return 0, "this pass has already claimed"
	}
	if time.Now().Unix() >= d.deadline {
		return 0, "the claim window is closed"
	}
	return d.perTier[p.tier], ""
}

func mustDrop(id uint64) *drop {
	d, ok := drops.Get(key(id)).(*drop)
	if !ok {
		panic("drop not found")
	}
	return d
}
