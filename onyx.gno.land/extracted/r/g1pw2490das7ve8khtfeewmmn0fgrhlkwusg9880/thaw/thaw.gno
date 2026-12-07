// Realm thaw holds the gno.land genesis allocation as one Merkle root and lets any
// holder prove their row once. After that, every realm can ask exact questions about
// that address: its genesis allocation, what is still vesting-locked, what it can
// move now, and when the rest thaws.
//
// A realm cannot read vesting today (gnolang/gno#6235): banker.GetCoins reports
// locked and spendable coins as one number. Thaw answers from the genesis sheet
// itself, proven, so no figure here rests on anyone's word.
package thaw

import (
	"chain"
	"chain/banker"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	sheet "gno.land/p/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/thaw"
)

// Denom is the only coin the sheet allocates.
const Denom = "ugnot"

type record struct {
	row    sheet.Row
	by     address // who submitted the proof (anyone may prove any row)
	height int64
	at     int64
}

var (
	root          []byte
	proven        avl.Tree // address string -> *record
	order         []address
	provenUgnot   int64
	provenVesting int64
)

func init() {
	b, err := hex.DecodeString(Root)
	if err != nil || len(b) != 32 {
		panic("thaw: bad root constant")
	}
	root = b
}

// Prove records one sheet row after checking its two Merkle paths against Root.
// Anyone may submit any row, since the proof is public data; a row can be proven once.
func Prove(cur realm, row string, leafIndex, leafTotal int, leafAunts, shardRoot string, shardIndex int, shardAunts string) {
	p, err := sheet.DecodeProof(row, leafIndex, leafTotal, leafAunts, shardRoot, shardIndex, shardAunts)
	if err != nil {
		panic(err.Error())
	}
	r, err := sheet.Verify(root, p)
	if err != nil {
		panic(err.Error())
	}
	key := r.Addr.String()
	if proven.Has(key) {
		panic("thaw: " + key + " is already proven")
	}
	by := cur.Previous().Address()
	rec := &record{row: r, by: by, height: chainHeight(), at: now()}
	proven.Set(key, rec)
	order = append(order, r.Addr)
	provenUgnot += r.Total
	provenVesting += r.Vesting
	chain.Emit("Proven",
		"addr", key,
		"by", by.String(),
		"total", strconv.FormatInt(r.Total, 10),
		"vesting", strconv.FormatInt(r.Vesting, 10))
}

func lookup(addr address) (*record, bool) {
	v := proven.Get(addr.String())
	if v == nil {
		return nil, false
	}
	return v.(*record), true
}

// IsProven reports whether addr's genesis row is on record. It is also the answer to
// "is this a genesis holder", for realms that gate or reward by genesis allocation.
func IsProven(addr address) bool { return proven.Has(addr.String()) }

// AllocationOf is addr's genesis allocation in ugnot.
func AllocationOf(addr address) (ugnot int64, ok bool) {
	r, ok := lookup(addr)
	if !ok {
		return 0, false
	}
	return r.row.Total, true
}

// ScheduleOf has the same shape as gno.land/r/moul/vesting/v0.ScheduleOf, so a
// realm reading one can read the other; here the schedule is proven, not declared.
func ScheduleOf(addr address) (original, start, end int64, delayed, ok bool) {
	r, found := lookup(addr)
	if !found {
		return 0, 0, 0, false, false
	}
	return r.row.Vesting, r.row.Start, r.row.End, r.row.Delayed, true
}

// LockedAt is what addr cannot transfer at unix time t, per its proven schedule.
func LockedAt(addr address, t int64) (ugnot int64, ok bool) {
	r, found := lookup(addr)
	if !found {
		return 0, false
	}
	return r.row.Locked(t), true
}

// LockedOf is what addr cannot transfer at the current block time.
func LockedOf(addr address) (ugnot int64, ok bool) { return LockedAt(addr, now()) }

// SpendableOf is what addr can transfer now: its balance minus what is still locked.
// It is only meaningful on mainnet, where the balance belongs to the genesis account.
func SpendableOf(addr address) (ugnot int64, ok bool) {
	r, found := lookup(addr)
	if !found {
		return 0, false
	}
	return r.row.Spendable(balanceOf(addr), now()), true
}

// ThawedBetween is how much of addr's schedule unlocks between two unix times.
func ThawedBetween(addr address, from, to int64) (ugnot int64, ok bool) {
	r, found := lookup(addr)
	if !found {
		return 0, false
	}
	return r.row.ThawedBetween(from, to), true
}

// FullyVestedAt is when addr has nothing locked (0 if it never had a schedule).
func FullyVestedAt(addr address) (unix int64, ok bool) {
	r, found := lookup(addr)
	if !found {
		return 0, false
	}
	return r.row.FullyVestedAt(), true
}

// Count is how many rows have been proven.
func Count() int { return proven.Size() }

// ProvenTotals are the summed genesis allocation and vesting of proven rows, in ugnot.
func ProvenTotals() (allocation, vesting int64) { return provenUgnot, provenVesting }

// LockedSupply is roughly what the whole sheet still has locked at unix time t. It
// runs the shared schedule on the summed amount, so it can differ from the per-row
// sum by at most one ugnot per row.
func LockedSupply(t int64) int64 {
	main := sheet.Row{Vesting: MainVestingUgnot, Start: MainStart, End: MainEnd}
	cliff := sheet.Row{Vesting: CliffUgnot, End: CliffEnd, Delayed: true}
	return main.Locked(t) + cliff.Locked(t)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf(Denom)
}

// now is the block time: the same clock the chain checks vesting against.
func now() int64 { return time.Now().Unix() }
