package brinewar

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
	BountyCap      = 25
	TreasurySeed   = 1000
	BlocksPerDay   = 24000
	HotCells       = 12
	MaxLine        = 240
)

var (
	ErrNoNauarch   = errors.New("brinewar: the Nauarch has not taken command yet")
	ErrNotNauarch  = errors.New("brinewar: only the Nauarch can do that")
	ErrNauarchSeat = errors.New("brinewar: this battle is reserved for the Nauarch")
	ErrLineLength  = errors.New("brinewar: line must be 1..240 characters")
)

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
		panic(ErrNoNauarch)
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
	return Gold.BalanceOf(nauarch)
}

func EntryFee() int64 {
	t := Treasury()
	if t >= EntryThreshold {
		return BaseEntry
	}
	return BaseEntry * (2*EntryThreshold - t) / EntryThreshold
}

func Bounty() int64 {
	b := Treasury() * BountyBps / 10000
	if b > BountyCap {
		return BountyCap
	}
	return b
}

func ChallengeNauarch(cur realm, rootHex string) int {
	if nauarch == "" {
		panic(ErrNoNauarch)
	}
	root, err := seabed.ParseHash(rootHex)
	must(err)
	captain := cur.Previous().Address()
	if captain == nauarch {
		panic(ErrOwnBattle)
	}
	enlist(captain, now())
	nextID++
	b := newBattle(nextID, captain, root, nil, now())
	b.VsNauarch = true
	stake := EntryFee()
	if have := Gold.BalanceOf(captain); stake > have {
		stake = have
	}
	if stake > 0 {
		must(treasury.Transfer(captain, escrow, stake))
	}
	b.Stake = stake
	battles.Set(key(b.ID), b)
	track(b)
	nauarchOps.Set(key(b.ID), true)
	emit("NauarchChallenged", b, "captain", captain.String(), "stake", strconv.FormatInt(stake, 10))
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
		panic(ErrNotNauarch)
	}
	emit("NauarchSays", b, "line", line)
}

func payout(b *Battle) {
	if !b.VsNauarch {
		return
	}
	nauarchOps.Remove(key(b.ID))
	captain := b.Sides[0].Captain
	switch {
	case b.Status == Cancelled || !b.scored():
		refund(b, captain)
	case b.Sides[b.Winner].Captain == captain:
		refund(b, captain)
		bounty := Bounty()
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
		sb.WriteString(strconv.Itoa(b.ID) + " " + strconv.Itoa(int(b.Status)) + " " + strconv.Itoa(b.Shooter) + " " + strconv.Itoa(b.Pending) + " " + strconv.FormatInt(b.Deadline, 10) + " " + strconv.Itoa(b.Winner))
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
