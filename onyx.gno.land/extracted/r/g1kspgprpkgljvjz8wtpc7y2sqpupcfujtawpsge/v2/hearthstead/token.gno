package hearthstead

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// HEARTH is Hearthstead's native on-chain utility token (the Gold balance
// inside each villager's inventory). Players acquire HEARTH by converting
// testnet GNOT from the Onyx faucet via BuyToken (1 GNOT = 50 HEARTH) or by
// earning it through trading, tavern orders, wandering merchant deals,
// sunberry harvests, and neighbourly watering.
//
// Exposes a clean GRC20-compatible pure-Gno interface (zero external imports)
// plus growth/upgrade sinks (ExpandFarm, UpgradeEnergy, Fertilize).

const (
	MaxExtraPlots        = 2
	MaxExtraEnergy       = 2
	FertilizeCost  int64 = 6
)

var (
	expandFarmCosts    = [MaxExtraPlots]int64{30, 60}
	upgradeEnergyCosts = [MaxExtraEnergy]int64{40, 80}
)

// GRC20-compatible read-only token interface.
func TokenName() string     { return "Hearthstead Coin" }
func TokenSymbol() string   { return "HEARTH" }
func TokenDecimals() int    { return 0 }
func VaultUgnot() int64     { return ugnotIn }
func TreasuryHearth() int64 { return treasury[Gold] }

// BalanceOf returns an address's HEARTH balance (0 if not yet a villager).
func BalanceOf(addr address) int64 {
	v, ok := villagers[addr]
	if !ok {
		return 0
	}
	return v.Res[Gold]
}

// TotalSupply returns all HEARTH in existence: what villagers hold, the Town
// Treasury, and the Market pool. Swaps and transfers only move it around.
func TotalSupply() int64 {
	total := treasury[Gold] + marketPool[Gold]
	for _, a := range joinOrder {
		total += villagers[a].Res[Gold]
	}
	return total
}

// Transfer sends HEARTH directly to another villager's Gno address (GRC20 style).
func Transfer(cur realm, to address, amount int64) {
	v := mustVillager(ownerOnly())
	now := time.Now()
	rollDay(now)
	if to == v.Addr {
		panic("cannot transfer HEARTH to yourself")
	}
	dst, ok := villagers[to]
	if !ok {
		panic("recipient is not a Hearthstead villager yet")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if v.Res[Gold] < amount {
		panic("you only have " + i64(v.Res[Gold]) + " HEARTH")
	}
	v.Res[Gold] -= amount
	dst.Res[Gold] += amount
	chain.Emit("Transfer", "from", v.Addr.String(), "to", to.String(), "amount", i64(amount))
}

// BuyToken converts GNOT sent with the transaction (e.g. from the Onyx faucet)
// into HEARTH at 1 GNOT = 50 HEARTH. Alias to BuyGold with clearer token UX.
func BuyToken(cur realm) {
	runtime.AssertOriginCall()
	buyGold(mustVillager(caller()), unsafe.OriginSend())
}

// ExpandFarm spends HEARTH to permanently expand your crop plot limit (+2 plots
// per tier, up to 12 plots total). Spent HEARTH flows into the Town Treasury.
func ExpandFarm(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if v.ExtraPlots >= MaxExtraPlots {
		panic("your farm capacity is already at maximum (" + strconv.Itoa(v.maxPlots()) + " plots)")
	}
	cost := expandFarmCosts[v.ExtraPlots]
	if v.Res[Gold] < cost {
		panic("expanding your farm costs " + i64(cost) + " HEARTH")
	}
	v.Res[Gold] -= cost
	treasury[Gold] += cost
	v.ExtraPlots++
	chain.Emit("ExpandFarm", "villager", v.Addr.String(), "maxPlots", strconv.Itoa(v.maxPlots()))
}

// UpgradeEnergy spends HEARTH to permanently increase daily instant action
// energy (+1 per tier, up to 6 actions/day for Forage, Chop, and Mine).
func UpgradeEnergy(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if v.ExtraEnergy >= MaxExtraEnergy {
		panic("your daily energy is already at maximum (" + strconv.Itoa(v.maxEnergy()) + "/day)")
	}
	cost := upgradeEnergyCosts[v.ExtraEnergy]
	if v.Res[Gold] < cost {
		panic("upgrading daily energy costs " + i64(cost) + " HEARTH")
	}
	v.Res[Gold] -= cost
	treasury[Gold] += cost
	v.ExtraEnergy++
	chain.Emit("UpgradeEnergy", "villager", v.Addr.String(), "maxEnergy", strconv.Itoa(v.maxEnergy()))
}

// Fertilize spends FertilizeCost HEARTH on a growing crop within BuildReach to
// slash remaining grow time by 60% and boost harvest yield by +35%.
func Fertilize(cur realm, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	is := mustBeHome(v)
	mustReachOnIsle(v, x, y, "fertilize")
	p := is.plotAt(x, y)
	if p == nil || p.Crop < 0 {
		panic("nothing is growing there")
	}
	if p.Fertilized {
		panic("this crop is already fertilized")
	}
	if !now.Before(p.ReadyAt) {
		panic("this crop is already ripe and ready to harvest")
	}
	if v.Res[Gold] < FertilizeCost {
		panic("fertilizing costs " + i64(FertilizeCost) + " HEARTH")
	}
	v.Res[Gold] -= FertilizeCost
	treasury[Gold] += FertilizeCost
	rem := p.ReadyAt.Sub(now)
	p.ReadyAt = now.Add(rem * 40 / 100)
	p.Fertilized = true
	chain.Emit("Fertilize", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}
