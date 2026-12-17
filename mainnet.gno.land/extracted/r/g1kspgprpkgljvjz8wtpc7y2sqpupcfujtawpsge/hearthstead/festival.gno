package hearthstead

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"
)

// ---------------------------------------------------------------- festivals

const (
	FestivalCost     int64 = 20 // gold (paid from treasury first, shortfall from host)
	FestivalDuration       = 24 * time.Hour
	FestivalMinRep   int64 = 50 // Builder rank
	FestivalHostRep  int64 = 15
	GrantMinRep      int64 = 200 // Mason rank
)

var (
	festivalStart time.Time
	festivalEnd   time.Time
	festivalHost  address
	festivalCount int
)

func festivalActive(t time.Time) bool {
	return !festivalEnd.IsZero() && !t.Before(festivalStart) && t.Before(festivalEnd)
}

// StartFestival opens a 24-hour Town Festival (+25% job/forage yields and
// +25% build reputation for everyone, plus lantern/firework map art).
// Uses gold from the town treasury first; the host covers any shortfall.
func StartFestival(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if v.Rep < FestivalMinRep {
		panic("starting a festival needs the rank Builder (" + i64(FestivalMinRep) + " reputation)")
	}
	if festivalActive(now) {
		panic("a festival is already underway for " + dur(festivalEnd.Sub(now)))
	}
	fromTreasury := minI64(treasury[Gold], FestivalCost)
	fromSelf := FestivalCost - fromTreasury
	if v.Res[Gold] < fromSelf {
		panic("festival costs " + i64(FestivalCost) + " gold (" + i64(fromTreasury) + " in treasury, you need " + i64(fromSelf) + " more)")
	}
	treasury[Gold] -= fromTreasury
	v.Res[Gold] -= fromSelf
	festivalStart = now
	festivalEnd = now.Add(FestivalDuration)
	festivalHost = v.Addr
	festivalCount++
	addRep(v, FestivalHostRep)
	logEvent(v.Name + " opened a 24h Town Festival! (+25% yields & rep)")
	chain.Emit("Festival", "host", v.Addr.String(), "count", strconv.Itoa(festivalCount))
}

// TreasuryGrant lets a Mason or Elder allocate materials held in the town
// treasury (from fees and abandoned sites) into an active construction site.
// Grants give no personal reputation so stewards cannot self-farm rank.
func TreasuryGrant(cur realm, site int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	sweep(now)
	if v.Rep < GrantMinRep {
		panic("treasury grants need the rank Mason (" + i64(GrantMinRep) + " reputation)")
	}
	s, _ := findSite(site)
	if s == nil {
		panic("no open construction site #" + strconv.Itoa(site))
	}
	var granted Bundle
	var total int64
	for r := 0; r < numRes; r++ {
		need := s.Need[r] - s.Paid[r]
		if need <= 0 || treasury[r] <= 0 {
			continue
		}
		give := minI64(need, treasury[r])
		treasury[r] -= give
		s.Paid[r] += give
		granted[r] = give
		total += give
	}
	if total == 0 {
		panic("the treasury has no materials needed by site #" + strconv.Itoa(site))
	}
	s.LastPay = now
	logEvent(v.Name + " granted " + granted.String() + " from the treasury to #" + strconv.Itoa(s.ID) + " " + kinds[s.Kind].Name)
	chain.Emit("TreasuryGrant", "steward", v.Addr.String(), "site", strconv.Itoa(s.ID), "amount", i64(total))
	if s.Paid.Covers(s.Need) {
		complete(s, now)
	}
}

// ---------------------------------------------------------------- wandering merchant

const (
	MerchantReach       = 2
	MerchantRep   int64 = 15
)

type MerchantOffer struct {
	SeasonIdx int64
	X, Y      int
	Res       int
	Qty       int64
	Gold      int64
}

func seasonIndex(t time.Time) int64 {
	return t.Unix() / int64(SeasonLength/time.Second)
}

// merchantPos picks a deterministic walkable tile 10..26 tiles from the world
// centre for each 3-day season.
func merchantPos(sIdx int64) (int, int) {
	cx, cy := WorldW/2, WorldH/2
	s := int(sIdx & 0x7fffffff)
	for try := 0; try < 64; try++ {
		h := hash32(s, try, worldSeed+19)
		dx := int(h%53) - 26
		dy := int((h>>16)%53) - 26
		d := dist(0, 0, dx, dy)
		if d < 10 || d > 26 {
			continue
		}
		x, y := cx+dx, cy+dy
		if inWorld(x, y) && buildableTerrain(terrainAt(x, y)) {
			return x, y
		}
	}
	return cx, cy
}

// merchantOffer derives the Wandering Merchant's camp and deal for a season.
func merchantOffer(t time.Time) MerchantOffer {
	sIdx := seasonIndex(t)
	h := sha256.Sum256([]byte("hearthstead/merchant/" + strconv.FormatInt(sIdx, 10)))
	x, y := merchantPos(sIdx)
	res := int(h[0]) % 3 // wood, stone or food
	qty := int64(15 + 5*(int(h[1])%4))
	gold := int64(8 + int(h[2])%7)
	if res == Stone {
		gold += 3
	}
	return MerchantOffer{SeasonIdx: sIdx, X: x, Y: y, Res: res, Qty: qty, Gold: gold}
}

// VisitMerchant trades with the seasonal Wandering Merchant when standing
// within MerchantReach tiles of their camp. Once per villager per season.
func VisitMerchant(cur realm) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	m := merchantOffer(now)
	if dist(v.X, v.Y, m.X, m.Y) > MerchantReach {
		panic("stand within " + itoa(MerchantReach) + " tiles of the merchant at " + coordName(m.X, m.Y))
	}
	if v.MerchantSeen == m.SeasonIdx {
		panic("you already traded with the merchant this season")
	}
	if v.Res[m.Res] < m.Qty {
		panic("the merchant wants " + i64(m.Qty) + " " + resNames[m.Res])
	}
	v.Res[m.Res] -= m.Qty
	v.Res[Gold] += m.Gold
	addRep(v, MerchantRep)
	v.MerchantSeen = m.SeasonIdx
	chain.Emit("VisitMerchant", "villager", v.Addr.String(), "season", i64(m.SeasonIdx), "gold", i64(m.Gold))
}
