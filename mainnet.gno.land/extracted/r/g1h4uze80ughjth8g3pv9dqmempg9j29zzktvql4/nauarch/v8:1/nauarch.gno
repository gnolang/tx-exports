package nauarch

import (
	"chain"
	"errors"
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const (
	BaseEntry      = 10
	EntryThreshold = 500
	BountyBps      = 500
	BountyCap      = 50
	TopTier        = 3
	TreasurySeed   = 1000
	BlocksPerDay   = 24000
	HotCells       = 12
	MaxLine        = 240
)

var (
	ErrNoNauarch   = errors.New("nauarch: the Nauarch has not taken command yet")
	ErrNotNauarch  = errors.New("nauarch: only the Nauarch can do that")
	ErrNauarchSeat = errors.New("nauarch: this battle is reserved for the Nauarch")
	ErrLineLength  = errors.New("nauarch: line must be 1..240 bytes")
	ErrBadNauarch  = errors.New("nauarch: the Nauarch must be a valid address")
	ErrSelfBattle  = errors.New("nauarch: the Nauarch cannot challenge himself")
	ErrNotHisFight = errors.New("nauarch: the Nauarch speaks only in battles against him")
	ErrNoTier      = errors.New("nauarch: no such captain on the Nauarch's ladder")
	ErrTierLocked  = errors.New("nauarch: beat the captain below first")
)

type Tier struct {
	Title string
	Name  string
	Share int64
	Cap   int64
}

var Tiers = []Tier{
	{"Lieutenant", "Lieutenant Brack", 1, 8},
	{"Commodore", "Commodore Hale", 2, 16},
	{"Vice-Admiral", "Vice-Admiral Sorn", 3, 30},
	{"Nauarch", "The Nauarch", 4, BountyCap},
}

var (
	admin      *ownable.Ownable
	nauarch    address
	seeded     bool
	heat       [seabed.Cells]int
	boards     int
	heatDay    avl.Tree
	nauarchOps avl.Tree
	escrow     address
)

func initNauarch(cur realm) {
	admin = ownable.NewWithAddress(namespaceOwner(cur.PkgPath()))
	escrow = cur.Address()
}

func namespaceOwner(pkgPath string) address {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 || !address(parts[2]).IsValid() {
		panic(ErrNoNauarch)
	}
	return address(parts[2])
}

func SetNauarch(cur realm, addr address) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if !addr.IsValid() {
		panic(ErrBadNauarch)
	}
	nauarch = addr
	enlist(addr, now())
	if !seeded {
		seeded = true
		must(treasury.Mint(addr, TreasurySeed))
	}
	chain.Emit("NauarchAppointed", "nauarch", addr.String())
}

func Nauarch() address {
	return nauarch
}

func Treasury() int64 {
	if nauarch == "" {
		return 0
	}
	return gold.BalanceOf(nauarch)
}

func baseEntry() int64 {
	t := Treasury()
	if t >= EntryThreshold {
		return BaseEntry
	}
	return BaseEntry * (2*EntryThreshold - t) / EntryThreshold
}

func tierOf(t int) Tier {
	if t < 0 || t >= len(Tiers) {
		panic(ErrNoTier)
	}
	return Tiers[t]
}

func TierEntry(t int) int64 {
	e := baseEntry() * tierOf(t).Share / Tiers[TopTier].Share
	if e < 1 {
		return 1
	}
	return e
}

func TierBounty(t int) int64 {
	b := Treasury() * BountyBps / 10000
	if c := tierOf(t).Cap; b > c {
		return c
	}
	return b
}

func EntryFee() int64 {
	return TierEntry(TopTier)
}

func Bounty() int64 {
	return TierBounty(TopTier)
}

func LadderOf(addr address) int {
	if c, ok := captainOf(addr); ok {
		return c.Ladder
	}
	return 0
}

func ChallengeNauarch(cur realm, rootHex string, tier int) int {
	if nauarch == "" {
		panic(ErrNoNauarch)
	}
	tierOf(tier)
	root, err := seabed.ParseHash(rootHex)
	must(err)
	captain := cur.Previous().Address()
	if captain == nauarch {
		panic(ErrSelfBattle)
	}
	countFight(enlist(captain, now()))
	if tier > LadderOf(captain) {
		panic(ErrTierLocked)
	}
	nextID++
	b := newBattle(nextID, captain, root, nil, now())
	b.VsNauarch = true
	b.Tier = tier
	stake := TierEntry(tier)
	if have := gold.BalanceOf(captain); stake > have {
		stake = have
	}
	if stake > 0 {
		must(treasury.Transfer(captain, escrow, stake))
	}
	b.Stake = stake
	battles.Set(key(b.ID), b)
	track(b)
	nauarchOps.Set(key(b.ID), true)
	emit("NauarchChallenged", b, "captain", captain.String(), "stake", strconv.FormatInt(stake, 10), "tier", strconv.Itoa(tier))
	return b.ID
}

func Speak(cur realm, id int, line string) {
	if cur.Previous().Address() != nauarch || nauarch == "" {
		panic(ErrNotNauarch)
	}
	if len(line) == 0 || len(line) > MaxLine {
		panic(ErrLineLength)
	}
	b := load(id)
	if !b.VsNauarch {
		panic(ErrNotHisFight)
	}
	emit("NauarchSays", b, "line", line)
}

func payout(b *Battle) {
	if !b.VsNauarch {
		return
	}
	if b.Status == Cancelled || b.Sides[1].Revealed {
		nauarchOps.Remove(key(b.ID))
	}
	captain := b.Sides[0].Captain
	switch {
	case b.Status == Cancelled || !b.scored():
		refund(b, captain)
	case b.Sides[b.Winner].Captain == captain:
		refund(b, captain)
		climb(b, captain)
		bounty := TierBounty(b.Tier)
		if bounty > 0 {
			must(treasury.Transfer(nauarch, captain, bounty))
			emit("BountyPaid", b, "captain", captain.String(), "gold", strconv.FormatInt(bounty, 10))
		}
	default:
		if b.Stake > 0 {
			must(treasury.Transfer(escrow, nauarch, b.Stake))
		}
	}
	b.Stake = 0
}

func climb(b *Battle, captain address) {
	c, ok := captainOf(captain)
	if !ok || b.Tier != c.Ladder || c.Ladder >= TopTier {
		return
	}
	c.Ladder = b.Tier + 1
	emit("LadderClimbed", b, "captain", captain.String(), "tier", strconv.Itoa(c.Ladder), "next", Tiers[c.Ladder].Name)
}

func refund(b *Battle, captain address) {
	if b.Stake > 0 {
		must(treasury.Transfer(escrow, captain, b.Stake))
	}
}

func chart(b *Battle, seat int, cells []int) bool {
	if !b.VsNauarch || seat != 0 || !b.Sides[seat].Valid || b.Shots < ScoredShots {
		return false
	}
	captain := b.Sides[seat].Captain.String()
	day := now() / BlocksPerDay
	if last, ok := heatDay.Get(captain).(int64); ok && last == day {
		return false
	}
	heatDay.Set(captain, day)
	for i, c := range cells {
		heat[i] += c
	}
	boards++
	emit("AdmiraltyCharted", b, "captain", captain, "boards", strconv.Itoa(boards))
	return true
}

func Heat() string {
	var sb strings.Builder
	sb.WriteString(strconv.Itoa(boards))
	for _, h := range heat {
		sb.WriteString(",")
		sb.WriteString(strconv.Itoa(h))
	}
	return sb.String()
}

func hottest(n int) []int {
	out := []int{}
	used := [seabed.Cells]bool{}
	for len(out) < n {
		best := -1
		for i := 0; i < seabed.Cells; i++ {
			if used[i] || heat[i] == 0 {
				continue
			}
			if best < 0 || heat[i] > heat[best] {
				best = i
			}
		}
		if best < 0 {
			break
		}
		used[best] = true
		out = append(out, best)
	}
	return out
}

func NauarchJobs() string {
	var sb strings.Builder
	nauarchOps.Iterate("", "", func(k string, _ any) bool {
		b, ok := battles.Get(k).(*Battle)
		if !ok {
			return false
		}
		if sb.Len() > 0 {
			sb.WriteString(";")
		}
		sb.WriteString(strconv.Itoa(b.ID) + " " + strconv.Itoa(int(b.Status)) + " " + strconv.Itoa(b.Shooter) + " " + strconv.Itoa(b.Pending) + " " + strconv.FormatInt(b.Deadline, 10) + " " + strconv.Itoa(b.Winner) + " " + strconv.Itoa(int(b.Reason)) + " " + flag(b.scored()) + " " + flag(b.Sides[1].Revealed))
		return false
	})
	return sb.String()
}

func Marks(id int, seat int) string {
	b, ok := find(id)
	if !ok || seat < 0 || seat > 1 {
		return ""
	}
	out := make([]byte, seabed.Cells)
	for i, m := range b.Sides[seat].Marks {
		out[i] = byte('0' + int(m))
	}
	return string(out)
}

func BattleView(id int) string {
	b, ok := find(id)
	if !ok {
		return ""
	}
	return strconv.Itoa(int(b.Status)) + " " + strconv.Itoa(b.Shooter) + " " + strconv.Itoa(b.Pending) + " " + strconv.Itoa(b.Winner)
}

func flag(v bool) string {
	if v {
		return "1"
	}
	return "0"
}
